import 'dart:async';
import 'dart:convert';
import 'dart:io' show WebSocket;
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';

/// Tri-state result of a token-refresh attempt. A failed refresh is NOT
/// always a dead session: a 4xx from /auth/token/refresh/ means the refresh
/// token was revoked/expired (re-login required), but a timeout, socket
/// error or 5xx is a transient backend/network problem and must NOT erase
/// the saved session — otherwise a brief outage while the access token is
/// expired logs the user out for no reason.
enum _RefreshOutcome { success, revoked, transient }

class ApiService {
  ApiService._();

  static const String _base =
      'https://ai-mshm-backend-d47t.onrender.com/api/v1';
  static const Duration _timeout = Duration(seconds: 90);

  static const _storage = FlutterSecureStorage();
  static const _kAccess = 'access_token';
  static const _kRefresh = 'refresh_token';
  static const _kActiveCacheAccount = 'active_cache_account';
  static const _kApiCacheIndex = 'api_cache_index';
  static int _sessionGeneration = 0;

  static Future<String?> getAccessToken() async => _storage.read(key: _kAccess);
  static Future<String?> getRefreshToken() async =>
      _storage.read(key: _kRefresh);

  static Future<void> _saveTokens(String access, String refresh) async {
    await _storage.write(key: _kAccess, value: access);
    await _storage.write(key: _kRefresh, value: refresh);
  }

  static void Function()? onSessionExpired;
  static void Function()? onSessionRestored;

  static Future<void> clearTokens({bool notifySessionExpired = false}) async {
    // In-flight requests/refreshes from the signed-out account must not write
    // credentials or cached responses back after logout/account switching.
    _sessionGeneration++;
    disconnectSocket();
    await _storage.deleteAll();
    await _clearAccountScopedPrefs();
    if (notifySessionExpired) onSessionExpired?.call();
  }

  /// Removes per-account completion state that the tools screens and dashboard
  /// cache locally in SharedPreferences (written by weekly_tools.dart). These
  /// keys are NOT user-scoped, so without clearing them here, logging into a
  /// different account on the same device would show the previous account's
  /// "done" flags. The server remains the source of truth — on the next login
  /// the tools/dashboard re-fetch and re-persist the current account's real
  /// state.
  static Future<void> _clearAccountScopedPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in const [
      'tool_done_mfg',
      'tool_done_phq4',
      'tool_done_sleep',
      'last_completed_at_mood',
      'last_completed_at_focus',
      'mood_check_today',
      'male_hair_pattern_history',
      'hrv_history',
      'user_sex',
    ]) {
      await prefs.remove(key);
    }
  }

  /// Whether local credentials are available. This is only a fast local
  /// signal; [ensureSessionValid] checks expiry through the backend refresh
  /// contract before startup is treated as fully restored.
  static Future<bool> get isLoggedIn async {
    return await getAccessToken() != null || await getRefreshToken() != null;
  }

  /// Validate the access credential using the backend's refresh contract.
  /// A transient network/backend failure preserves the local session for
  /// offline use; an explicit refresh rejection clears it.
  static Future<bool> ensureSessionValid() async {
    final access = await getAccessToken();
    final refresh = await getRefreshToken();
    if (access == null && refresh == null) return false;
    if (access != null && !_jwtExpired(access)) return true;
    final outcome = await refreshSession();
    if (outcome == _RefreshOutcome.success ||
        outcome == _RefreshOutcome.transient) {
      return true;
    }
    await clearTokens();
    return false;
  }

  static Map<String, String> get _json => {'Content-Type': 'application/json'};

  static Future<Map<String, String>> _authHeaders() async {
    var token = await getAccessToken();
    // Proactively refresh when the access token is expired or about to
    // expire so callers don't eat a 401 round-trip (and a burst of parallel
    // 401s can't race the rotating refresh token).
    if (token != null && _jwtExpired(token)) {
      if (await refreshToken()) token = await getAccessToken();
    }
    return {
      'Content-Type': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
    };
  }

  /// True when the JWT's `exp` claim is missing/unparseable is treated as
  /// NOT expired (don't churn refreshes on opaque tokens).
  static bool _jwtExpired(String token) {
    try {
      final parts = token.split('.');
      if (parts.length < 2) return false;
      final payload =
          utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
      final exp = (jsonDecode(payload) as Map<String, dynamic>)['exp'];
      if (exp is! num) return false;
      return DateTime.now().millisecondsSinceEpoch >= (exp.toInt() - 30) * 1000;
    } catch (_) {
      return false;
    }
  }

  /// Global hook fired whenever any endpoint returns HTTP 402 with
  /// `data.code == 'subscription_inactive'`. Wired to the paywall in
  /// main.dart. The request itself is never retried.
  static void Function(Map<String, dynamic> body)? onSubscriptionInactive;

  static bool _isSubscriptionInactiveBody(Map<String, dynamic> decoded) {
    final d = decoded['data'];
    return d is Map && d['code'] == 'subscription_inactive';
  }

  /// True when a decoded response body is a 402 subscription_inactive
  /// envelope (tagged `_subscriptionInactive` or matching `data.code`).
  static bool isSubscriptionInactive(Map<String, dynamic> body) {
    if ((body['_statusCode'] as int? ?? 0) != 402) return false;
    return body['_subscriptionInactive'] == true ||
        _isSubscriptionInactiveBody(body);
  }

  static Map<String, dynamic> _decode(http.Response r) {
    if (r.body.isEmpty) return {'_statusCode': r.statusCode};
    try {
      final decoded = jsonDecode(r.body);
      if (decoded is Map<String, dynamic>) {
        decoded['_statusCode'] = r.statusCode;
        decoded['_fromCache'] = r.headers['x-aimher-cache'] == 'last-known-good';
        if (r.statusCode == 402 && _isSubscriptionInactiveBody(decoded)) {
          decoded['_subscriptionInactive'] = true;
          onSubscriptionInactive?.call(decoded);
        }
        return decoded;
      }
      if (decoded is List) {
        return {'_statusCode': r.statusCode, 'data': decoded};
      }
      return {'_statusCode': r.statusCode, '_rawBody': r.body};
    } catch (_) {
      return {'_statusCode': r.statusCode, '_rawBody': r.body};
    }
  }

  static bool isSuccess(Map<String, dynamic> body) {
    final code = body['_statusCode'] as int? ?? 0;
    if (code == 200 || code == 201) return true;
    return body['success'] == true ||
        body['status']?.toString().toLowerCase() == 'success';
  }

  // ── wake-up ───────────────────────────────────────────────────────────────

  /// Wake the Render backend (cold starts take ~30-60 s). Hits the public
  /// /health/ endpoint — a GET on /auth/login/ would 405.
  static Future<void> wakeUp() async {
    try {
      final root = _base.endsWith('/api/v1')
          ? _base.substring(0, _base.length - '/api/v1'.length)
          : _base;
      final r = await http
          .get(Uri.parse('$root/health/'))
          .timeout(const Duration(seconds: 10));
      debugPrint('>>> wakeUp: ${r.statusCode}');
    } catch (e) {
      debugPrint('>>> wakeUp error: $e');
    }
  }

  // ── WebSocket (guide §6) ──────────────────────────────────────────────────
  //
  // Single shared connection to wss://…/ws/notifications/?token=<JWT>.
  // Both the dashboard (prediction_update) and the notification badge
  // (new_notification / unread_count) subscribe to the same broadcast stream.

  static const String _wsBase =
      'wss://ai-mshm-backend-d47t.onrender.com/ws/notifications/';

  static WebSocket? _socket;
  static bool _socketConnecting = false;
  static Timer? _socketReconnect;
  static final StreamController<Map<String, dynamic>> _socketEvents =
      StreamController<Map<String, dynamic>>.broadcast();

  static Stream<Map<String, dynamic>> get socketEvents => _socketEvents.stream;

  static Future<void> connectSocket() async {
    if (_socketConnecting) return;
    if (_socket != null) return;
    final token = await getAccessToken();
    if (token == null) return;
    _socketConnecting = true;
    try {
      final ws = await WebSocket.connect(
        '$_wsBase?token=${Uri.encodeQueryComponent(token)}',
      ).timeout(const Duration(seconds: 20));
      _socket = ws;
      _socketConnecting = false;
      debugPrint('>>> WebSocket connected');
      ws.listen(
        (raw) {
          try {
            final decoded = jsonDecode(raw as String);
            if (decoded is Map<String, dynamic>) {
              _socketEvents.add(decoded);
            }
          } catch (_) {}
        },
        onDone: () {
          _socket = null;
          final code = ws.closeCode;
          if (code == 1000) return; // normal logout — do not reconnect
          _scheduleSocketReconnect(refresh: code == 4001);
        },
        onError: (Object e) {
          debugPrint('>>> WebSocket error: $e');
          _socket = null;
          _scheduleSocketReconnect();
        },
        cancelOnError: true,
      );
    } catch (e) {
      _socketConnecting = false;
      _socket = null;
      debugPrint('>>> WebSocket connect error: $e');
    }
  }

  static void _scheduleSocketReconnect({bool refresh = false}) {
    _socketReconnect?.cancel();
    _socketReconnect = Timer(const Duration(seconds: 5), () async {
      if (!await isLoggedIn) return;
      if (refresh) await refreshToken();
      await connectSocket();
    });
  }

  static void disconnectSocket() {
    _socketReconnect?.cancel();
    _socketReconnect = null;
    _socket?.close(1000);
    _socket = null;
  }

  // ── retry wrapper ─────────────────────────────────────────────────────────
  //
  // The backend runs on Render's free tier, which spins the service down
  // after ~15 minutes of inactivity. Cold starts take 30-60+ seconds, and
  // requests that land mid-restart intermittently fail with TLS handshake
  // errors (BAD_DECRYPT, TLSV1_ALERT_UNRECOGNIZED_NAME) rather than a clean
  // HTTP error — these show up as thrown exceptions, not bad status codes.
  // This wrapper retries those specific transient failures with a short
  // backoff instead of letting a single bad handshake silently kill a whole
  // dashboard refresh.
  static Future<http.Response> _withRetry(
    Future<http.Response> Function() request, {
    int maxAttempts = 3,
  }) async {
    final sessionGeneration = _sessionGeneration;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      if (sessionGeneration != _sessionGeneration) {
        return http.Response('{}', 401);
      }
      try {
        return await request();
      } catch (e) {
        final isTransient = e is http.ClientException ||
            e.toString().contains('HandshakeException') ||
            e.toString().contains('SocketException') ||
            e.toString().contains('TimeoutException') ||
            e.toString().contains('Connection closed');
        if (!isTransient || attempt == maxAttempts) rethrow;
        debugPrint('>>> retrying request (attempt $attempt failed: $e)');
        await Future.delayed(Duration(milliseconds: 800 * attempt));
      }
    }
    throw Exception('unreachable');
  }

  // ── authed HTTP wrappers ──────────────────────────────────────────────────

  // Concurrent identical GETs share one in-flight request. The dashboard
  // fires several loaders at once that hit the same endpoints (e.g.
  // /rppg-v8/sessions from both the RMSSD and Passive Sensing loaders), and
  // each duplicate is another queued request on the single-worker backend.
  static final Map<String, Future<http.Response>> _getInFlight = {};

  static bool _isCacheableGet(String path) => const [
        '/auth/me/',
        '/onboarding/profile/',
        '/checkin/today/',
        '/checkin/summary/',
        '/dashboard/today-summary/',
        '/predictions/comprehensive/',
        '/predictions/pcos/',
        '/predictions/latest/',
        '/mood/history',
        '/mood/predictions/latest',
      ].any(path.startsWith);

  static String _cacheKey(String account, String path) =>
      'api_cache_${base64Url.encode(utf8.encode('$account\n$path'))}';

  static Future<String?> _activeCacheAccount() async {
    try {
      return await _storage.read(key: _kActiveCacheAccount);
    } catch (_) {
      // Cache metadata is optional; it must never block an authenticated GET.
      return null;
    }
  }

  static Future<void> _activateCacheAccount(Map<String, dynamic> user) async {
    final identity = user['unique_id'] ?? user['id'] ?? user['email'];
    if (identity == null || identity.toString().trim().isEmpty) return;
    final account = identity.toString().trim().toLowerCase();
    final previous = await _activeCacheAccount();
    if (previous != account) await _clearApiCache();
    await _storage.write(key: _kActiveCacheAccount, value: account);
  }

  static Future<void> _clearApiCache() async {
    final rawIndex = await _storage.read(key: _kApiCacheIndex);
    if (rawIndex != null) {
      try {
        final keys = (jsonDecode(rawIndex) as List).whereType<String>();
        for (final key in keys) {
          await _storage.delete(key: key);
        }
      } catch (_) {
        // A corrupt index must not prevent the user from logging out.
      }
    }
    await _storage.delete(key: _kApiCacheIndex);
  }

  static Future<void> _writeApiCache(
      String path, String account, http.Response response) async {
    try {
      await _persistApiCache(path, account, response);
    } catch (_) {
      // A successful HTTP response is still authoritative if local storage
      // is full or unavailable. Never replace it with an older cached body.
      debugPrint('>>> secure cache write skipped (${path.split('?').first})');
    }
  }

  static Future<void> _persistApiCache(
      String path, String account, http.Response response) async {
    if (!_isCacheableGet(path) ||
        response.statusCode < 200 ||
        response.statusCode >= 300 ||
        response.bodyBytes.length > 128 * 1024) {
      return;
    }
    if (await _activeCacheAccount() != account) return;
    final key = _cacheKey(account, path);
    await _storage.write(key: key, value: response.body);
    final rawIndex = await _storage.read(key: _kApiCacheIndex);
    final keys = <String>{};
    if (rawIndex != null) {
      try {
        keys.addAll((jsonDecode(rawIndex) as List).whereType<String>());
      } catch (_) {}
    }
    keys.add(key);
    await _storage.write(
        key: _kApiCacheIndex, value: jsonEncode(keys.toList()));
  }

  static Future<http.Response?> _readApiCache(
      String path, String? account) async {
    try {
      return await _readStoredApiCache(path, account);
    } catch (_) {
      return null;
    }
  }

  static Future<http.Response?> _readStoredApiCache(
      String path, String? account) async {
    if (account == null || !_isCacheableGet(path) || !await isLoggedIn) {
      return null;
    }
    final body = await _storage.read(key: _cacheKey(account, path));
    if (body == null || body.isEmpty) return null;
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return null;
      // Yesterday's completion flags must not be restored as today's.
      if (path == '/checkin/today/' &&
          (decoded['data'] is! Map || decoded['data']['date'] != todayIso)) {
        return null;
      }
    } catch (_) {
      return null;
    }
    return http.Response(body, 200, headers: const {
      'content-type': 'application/json; charset=utf-8',
      'x-aimher-cache': 'last-known-good',
    });
  }

  /// Reads an encrypted last-known-good response without making a network
  /// request. Screens use this only for immediate restoration, then refresh.
  static Future<Map<String, dynamic>?> getCached(String path) async {
    try {
      final response = await _readApiCache(path, await _activeCacheAccount());
      return response == null ? null : _decode(response);
    } catch (e) {
      debugPrint('>>> secure cache read failed (${path.split('?').first})');
      return null;
    }
  }

  static Future<http.Response> _authedGetWithCache(
      String path, String? account) async {
    final generation = _sessionGeneration;
    try {
      final response = await _authedGetOnce(path);
      if (generation != _sessionGeneration) {
        return http.Response('{}', 401);
      }
      if (response.statusCode >= 200 &&
          response.statusCode < 300 &&
          account != null) {
        await _writeApiCache(path, account, response);
      } else if (response.statusCode >= 500 ||
          response.headers['x-aimher-auth-transient'] == 'true') {
        final cached = await _readApiCache(path, account);
        if (cached != null) {
          debugPrint('>>> secure cache fallback (${path.split('?').first})');
          return cached;
        }
      }
      return response;
    } catch (e, stack) {
      if (generation != _sessionGeneration) {
        return http.Response('{}', 401);
      }
      final cached = await _readApiCache(path, account);
      if (cached != null) {
        debugPrint(
            '>>> secure cache fallback after network failure (${path.split('?').first})');
        return cached;
      }
      Error.throwWithStackTrace(e, stack);
    }
  }

  static Future<http.Response> _authedGet(String path) async {
    final account = await _activeCacheAccount();
    final requestKey = '$_sessionGeneration::${account ?? 'no-account'}::$path';
    final inFlight = _getInFlight[requestKey];
    if (inFlight != null) return inFlight;
    final request = _authedGetWithCache(path, account);
    _getInFlight[requestKey] = request;
    return request.whenComplete(() {
      if (identical(_getInFlight[requestKey], request)) {
        _getInFlight.remove(requestKey);
      }
    });
  }

  static Future<http.Response> _authedGetOnce(String path) =>
      _withRetry(() async {
        final generation = _sessionGeneration;
        var h = await _authHeaders();
        var r = await http
            .get(Uri.parse('$_base$path'), headers: h)
            .timeout(_timeout);
        if (generation != _sessionGeneration) return http.Response('{}', 401);
        var refreshTransient = false;
        if (r.statusCode == 401) {
          final outcome = await refreshSession();
          if (generation != _sessionGeneration) return http.Response('{}', 401);
          if (outcome == _RefreshOutcome.success) {
            h = await _authHeaders();
            r = await http
                .get(Uri.parse('$_base$path'), headers: h)
                .timeout(_timeout);
          } else if (outcome == _RefreshOutcome.revoked) {
            await clearTokens(notifySessionExpired: true);
          } else {
            refreshTransient = true;
          }
          // transient: keep the saved session; surface the 401 to the caller
        }
        if (r.statusCode == 401 && refreshTransient) {
          return http.Response(r.body, r.statusCode, headers: {
            ...r.headers,
            'x-aimher-auth-transient': 'true',
          });
        }
        return r;
      });

  static Future<http.Response> _authedPost(
          String path, Map<String, dynamic> body) =>
      _withRetry(() async {
        final generation = _sessionGeneration;
        var h = await _authHeaders();
        var r = await http
            .post(Uri.parse('$_base$path'), headers: h, body: jsonEncode(body))
            .timeout(_timeout);
        if (generation != _sessionGeneration) return http.Response('{}', 401);
        if (r.statusCode == 401) {
          final outcome = await refreshSession();
          if (generation != _sessionGeneration) return http.Response('{}', 401);
          if (outcome == _RefreshOutcome.success) {
            h = await _authHeaders();
            r = await http
                .post(Uri.parse('$_base$path'),
                    headers: h, body: jsonEncode(body))
                .timeout(_timeout);
          } else if (outcome == _RefreshOutcome.revoked) {
            await clearTokens(notifySessionExpired: true);
          }
        }
        return r;
      });

  static Future<http.Response> _authedPatch(
          String path, Map<String, dynamic> body) =>
      _withRetry(() async {
        final generation = _sessionGeneration;
        var h = await _authHeaders();
        var r = await http
            .patch(Uri.parse('$_base$path'), headers: h, body: jsonEncode(body))
            .timeout(_timeout);
        if (generation != _sessionGeneration) return http.Response('{}', 401);
        if (r.statusCode == 401) {
          final outcome = await refreshSession();
          if (generation != _sessionGeneration) return http.Response('{}', 401);
          if (outcome == _RefreshOutcome.success) {
            h = await _authHeaders();
            r = await http
                .patch(Uri.parse('$_base$path'),
                    headers: h, body: jsonEncode(body))
                .timeout(_timeout);
          } else if (outcome == _RefreshOutcome.revoked) {
            await clearTokens(notifySessionExpired: true);
          }
        }
        return r;
      });

  static Future<http.Response> _authedPut(
          String path, Map<String, dynamic> body) =>
      _withRetry(() async {
        final generation = _sessionGeneration;
        var h = await _authHeaders();
        var r = await http
            .put(Uri.parse('$_base$path'), headers: h, body: jsonEncode(body))
            .timeout(_timeout);
        if (generation != _sessionGeneration) return http.Response('{}', 401);
        if (r.statusCode == 401) {
          final outcome = await refreshSession();
          if (generation != _sessionGeneration) return http.Response('{}', 401);
          if (outcome == _RefreshOutcome.success) {
            h = await _authHeaders();
            r = await http
                .put(Uri.parse('$_base$path'),
                    headers: h, body: jsonEncode(body))
                .timeout(_timeout);
          } else if (outcome == _RefreshOutcome.revoked) {
            await clearTokens(notifySessionExpired: true);
          }
        }
        return r;
      });

  static Future<http.Response> _authedDelete(String path) =>
      _withRetry(() async {
        final generation = _sessionGeneration;
        var h = await _authHeaders();
        var r = await http
            .delete(Uri.parse('$_base$path'), headers: h)
            .timeout(_timeout);
        if (generation != _sessionGeneration) return http.Response('{}', 401);
        if (r.statusCode == 401) {
          final outcome = await refreshSession();
          if (generation != _sessionGeneration) return http.Response('{}', 401);
          if (outcome == _RefreshOutcome.success) {
            h = await _authHeaders();
            r = await http
                .delete(Uri.parse('$_base$path'), headers: h)
                .timeout(_timeout);
          } else if (outcome == _RefreshOutcome.revoked) {
            await clearTokens(notifySessionExpired: true);
          }
        }
        return r;
      });

  // ── AUTH ──────────────────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> register({
    required String fullName,
    required String email,
    required String password,
    required String confirmPassword,
    String role = 'patient',
  }) async {
    // /direct/register/ takes the same body as /auth/register/ but also
    // creates the DirectPatientProfile that lab-results/triage endpoints
    // require — mobile signups must use it to match the web direct flow.
    final r = await http
        .post(
          Uri.parse('$_base/direct/register/'),
          headers: _json,
          body: jsonEncode({
            'full_name': fullName,
            'email': email,
            'password': password,
            'confirm_password': confirmPassword,
            'role': role,
          }),
        )
        .timeout(_timeout);
    debugPrint('>>> register: ${r.statusCode}');
    return _decode(r);
  }

  static Future<Map<String, dynamic>> login({
    required String email,
    required String password,
  }) async {
    // CORRECTED FIX: the documented request schema for POST /auth/login/
    // shows only ONE field — `email` — even though the doc text says it
    // "accepts email or unique_id". There is no separate `unique_id` (or
    // `patient_id`) request key documented anywhere in the API reference.
    // That means the backend reads a single field and accepts either an
    // email address or a patient ID (e.g. "MDC/2026/000001") as its value.
    //
    // The previous attempt sent patient IDs under a `unique_id` key, which
    // the backend likely never reads either — same class of bug as the
    // original `patient_id` key. Always sending under `email` matches the
    // documented single-field schema and mirrors what the web app's single
    // login input almost certainly does.
    final body = {'email': email, 'password': password};
    final r = await http
        .post(
          Uri.parse('$_base/auth/login/'),
          headers: _json,
          body: jsonEncode(body),
        )
        .timeout(_timeout);
    debugPrint('>>> login: ${r.statusCode}');
    final decoded = _decode(r);
    if (r.statusCode == 200 && isSuccess(decoded)) {
      final data = decoded['data'] as Map<String, dynamic>;
      final user = data['user'];
      if (user is Map) {
        final profile = Map<String, dynamic>.from(user);
        await _activateCacheAccount(profile);
        final account = await _activeCacheAccount();
        if (account != null) {
          await _writeApiCache(
            '/auth/me/',
            account,
            http.Response(jsonEncode({'success': true, 'data': profile}), 200),
          );
        }
      }
      await _saveTokens(data['access'] as String, data['refresh'] as String);
      onSessionRestored?.call();
    }
    return decoded;
  }

  // Deduplicates concurrent refresh attempts: the dashboard fires bursts of
  // parallel requests, and if several 401 at once they must share ONE refresh
  // call — SimpleJWT rotates the refresh token, so a second call with the
  // just-rotated-out token would fail and clearTokens() would log the user
  // out even though their session was perfectly valid.
  static Future<_RefreshOutcome>? _refreshInFlight;

  static Future<bool> refreshToken() async =>
      await refreshSession() == _RefreshOutcome.success;

  static Future<_RefreshOutcome> refreshSession() {
    final inFlight = _refreshInFlight;
    if (inFlight != null) return inFlight;
    final f = _doRefreshSession();
    _refreshInFlight = f;
    return f.whenComplete(() => _refreshInFlight = null);
  }

  static Future<_RefreshOutcome> _doRefreshSession() async {
    final generation = _sessionGeneration;
    final refresh = await getRefreshToken();
    if (refresh == null) return _RefreshOutcome.revoked;
    try {
      final r = await http
          .post(
            Uri.parse('$_base/auth/token/refresh/'),
            headers: _json,
            body: jsonEncode({'refresh': refresh}),
          )
          .timeout(_timeout);
      if (r.statusCode == 200) {
        final decoded = jsonDecode(r.body) as Map<String, dynamic>;
        // A logout or account switch may have happened while refresh was in
        // flight. Never restore that old account's credentials afterward.
        if (generation != _sessionGeneration ||
            await getRefreshToken() != refresh) {
          return _RefreshOutcome.transient;
        }
        await _storage.write(key: _kAccess, value: decoded['access'] as String);
        // ROTATE_REFRESH_TOKENS returns a new refresh token — persist it or
        // the stored one is blacklisted and the NEXT refresh fails, forcing
        // a logout ~one access-token lifetime later.
        final newRefresh = decoded['refresh'];
        if (newRefresh is String && newRefresh.isNotEmpty) {
          await _storage.write(key: _kRefresh, value: newRefresh);
        }
        return _RefreshOutcome.success;
      }
      if (generation != _sessionGeneration ||
          await getRefreshToken() != refresh) {
        return _RefreshOutcome.transient;
      }
      if (r.statusCode >= 400 && r.statusCode < 500) {
        return _RefreshOutcome.revoked;
      }
      return _RefreshOutcome.transient;
    } catch (_) {
      return _RefreshOutcome.transient;
    }
  }

  /// POST /auth/logout/ {refresh} — blacklists the refresh token server-side,
  /// then clears local tokens even if the network call fails.
  ///
  /// Also disassociates this device from the account on the server (best
  /// effort): unsubscribes the push endpoint while the token is still valid.
  /// Local scheduled notifications are cancelled by the caller via
  /// ReminderService — ApiService has no plugin dependency.
  static Future<void> logout() async {
    try {
      final refresh = await getRefreshToken();
      final access = await getAccessToken();
      if (refresh != null) {
        await http
            .post(Uri.parse('$_base/auth/logout/'),
                headers: {
                  'Content-Type': 'application/json',
                  if (access != null) 'Authorization': 'Bearer $access',
                },
                body: jsonEncode({'refresh': refresh}))
            .timeout(const Duration(seconds: 15));
      }
    } catch (_) {}
    // Best-effort push unsubscribe while credentials are still valid —
    // removes this device's endpoint from the signed-out account only.
    // Other devices keep their own subscriptions.
    try {
      await unsubscribePush();
    } catch (_) {}
    await clearTokens();
  }

  /// POST /auth/resend-verification/
  static Future<Map<String, dynamic>> resendVerification(String email) async {
    final r = await http
        .post(
          Uri.parse('$_base/auth/resend-verification/'),
          headers: _json,
          body: jsonEncode({'email': email}),
        )
        .timeout(_timeout);
    return _decode(r);
  }

  /// POST /auth/forgot-password/
  static Future<Map<String, dynamic>> forgotPassword(String email) async {
    final r = await http
        .post(
          Uri.parse('$_base/auth/forgot-password/'),
          headers: _json,
          body: jsonEncode({'email': email}),
        )
        .timeout(_timeout);
    return _decode(r);
  }

  /// POST /auth/reset-password/
  static Future<Map<String, dynamic>> resetPassword({
    required String token,
    required String password,
    required String confirmPassword,
  }) async {
    final r = await http
        .post(
          Uri.parse('$_base/auth/reset-password/'),
          headers: _json,
          body: jsonEncode({
            'token': token,
            'password': password,
            'confirm_password': confirmPassword,
          }),
        )
        .timeout(_timeout);
    return _decode(r);
  }

  /// GET /auth/me/
  static Future<Map<String, dynamic>> getMe() async {
    final response = await _authedGet('/auth/me/');
    final decoded = _decode(response);
    if (isSuccess(decoded) && decoded['data'] is Map) {
      await _activateCacheAccount(
          Map<String, dynamic>.from(decoded['data'] as Map));
      final account = await _activeCacheAccount();
      if (account != null) await _writeApiCache('/auth/me/', account, response);
    }
    return decoded;
  }

  /// PATCH /auth/me/
  static Future<Map<String, dynamic>> updateProfile(
          {required String fullName}) async =>
      _decode(await _authedPatch('/auth/me/', {'full_name': fullName}));

  /// PATCH /onboarding/profile/update/ — update onboarding/profile fields.
  static Future<Map<String, dynamic>> updateOnboardingProfile(
      Map<String, dynamic> body) async {
    final r = await _authedPatch('/onboarding/profile/update/', body);
    debugPrint('>>> updateOnboardingProfile: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /auth/me/change-password/
  static Future<Map<String, dynamic>> changePassword({
    required String oldPassword,
    required String newPassword,
  }) async =>
      _decode(await _authedPost('/auth/me/change-password/', {
        'old_password': oldPassword,
        'new_password': newPassword,
      }));

  static String loginRouteFor(Map<String, dynamic> user) {
    if (user['is_email_verified'] == false) return '/email-verify';
    if (user['onboarding_completed'] == false) return '/onboard';
    return '/dashboard';
  }

  // ── ONBOARDING ────────────────────────────────────────────────────────────

  /// GET /onboarding/profile/
  static Future<Map<String, dynamic>> getOnboardingProfile() async =>
      _decode(await _authedGet('/onboarding/profile/'));

  /// PATCH /onboarding/step/<step>/
  static Future<Map<String, dynamic>> saveOnboardingStep(
      int step, Map<String, dynamic> body) async {
    final r = await _authedPatch('/onboarding/step/$step/', body);
    debugPrint('>>> onboardingStep$step: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /onboarding/step/6/rppg/
  static Future<Map<String, dynamic>> saveOnboardingRppg(
      Map<String, dynamic> hrvData) async {
    final r = await _authedPost('/onboarding/step/6/rppg/', hrvData);
    debugPrint('>>> saveOnboardingRppg: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /onboarding/complete/
  static Future<Map<String, dynamic>> completeOnboarding() async =>
      _decode(await _authedPost('/onboarding/complete/', {}));

  // ── CHECK-IN ──────────────────────────────────────────────────────────────

  /// GET /checkin/today/
  //
  // FIX: this was the one endpoint in the whole file with no debugPrint,
  // which made it impossible to tell from logcat whether the call driving
  // the dashboard's completeness/streak/status display was succeeding,
  // failing, or returning stale data. Logging it the same way every other
  // endpoint is logged closes that blind spot.
  static Future<Map<String, dynamic>> getTodayStatus() async {
    final r = await _authedGet('/checkin/today/');
    debugPrint('>>> getTodayStatus: ${r.statusCode}');
    return _decode(r);
  }

  /// GET /checkin/hair-pattern/ — canonical hair-pattern endpoint.
  /// Falls back to legacy /checkin/mfg/ for backend compatibility.
  static Future<Map<String, dynamic>> getHairPattern() async {
    final r = await _authedGet('/checkin/hair-pattern/');
    final decoded = _decode(r);
    if (isSuccess(decoded)) return decoded;
    return _decode(await _authedGet('/checkin/mfg/'));
  }

  /// GET /checkin/mfg/  (legacy alias; prefer getHairPattern).
  static Future<Map<String, dynamic>> getMfg() async => getHairPattern();

  /// POST /checkin/hair-pattern/ — canonical hair-pattern save endpoint.
  /// Falls back to legacy /checkin/mfg/ for backend compatibility.
  static Future<Map<String, dynamic>> submitHairPattern(
      Map<String, dynamic> body) async {
    final r = await _authedPost('/checkin/hair-pattern/', body);
    final decoded = _decode(r);
    if (isSuccess(decoded)) return decoded;
    final legacy = await _authedPost('/checkin/mfg/', body);
    return _decode(legacy);
  }

  /// GET /dashboard/today-summary/ — latest rPPG session + mood log +
  /// check-in vitals, the single source for the eight Today's Summary cards.
  static Future<Map<String, dynamic>> getDashboardTodaySummary() async {
    final r = await _authedGet('/dashboard/today-summary/');
    debugPrint('>>> getDashboardTodaySummary: ${r.statusCode}');
    return _decode(r);
  }

  /// Legacy bool wrapper (prefer submitHairPattern).
  static Future<bool> submitMfg(Map<String, dynamic> body) async {
    final res = await submitHairPattern(body);
    return isSuccess(res);
  }

  /// POST /checkin/session/start/
  static Future<Map<String, dynamic>> startCheckinSession({
    required String period,
    String? checkinDate,
  }) async {
    final body = <String, dynamic>{
      'period': period,
      if (checkinDate != null) 'checkin_date': checkinDate,
    };
    return _decode(await _authedPost('/checkin/session/start/', body));
  }

  /// POST /checkin/morning/<session_id>/
  static Future<Map<String, dynamic>> saveMorningCheckinData(
          String sessionId, Map<String, dynamic> data) async =>
      _decode(await _authedPost('/checkin/morning/$sessionId/', data));

  /// GET /checkin/morning/<session_id>/ — saved morning record.
  static Future<Map<String, dynamic>> getMorningCheckinData(
          String sessionId) async =>
      _decode(await _authedGet('/checkin/morning/$sessionId/'));

  /// POST /checkin/evening/<session_id>/
  static Future<Map<String, dynamic>> saveEveningCheckinData(
          String sessionId, Map<String, dynamic> data) async =>
      _decode(await _authedPost('/checkin/evening/$sessionId/', data));

  /// POST /checkin/session/<session_id>/autosave/
  static Future<void> autosaveSession(String sessionId) async =>
      _authedPost('/checkin/session/$sessionId/autosave/', {});

  /// POST /checkin/session/<session_id>/submit/
  static Future<Map<String, dynamic>> submitCheckinSession(
          String sessionId) async =>
      _decode(await _authedPost('/checkin/session/$sessionId/submit/', {}));

  /// POST /checkin/hrv/
  static Future<Map<String, dynamic>> submitHrvData(
          Map<String, dynamic> hrvData) async =>
      _decode(await _authedPost('/checkin/hrv/', hrvData));

  /// GET /checkin/summary/<summary_date>/
  static Future<Map<String, dynamic>> getCheckinSummary(
          String summaryDate) async =>
      _decode(await _authedGet('/checkin/summary/$summaryDate/'));

  // ── rPPG / HRV ────────────────────────────────────────────────────────────

  /// POST /rppg/session
  ///
  /// `meanTemp` / `meanEda` are not camera-measurable; the endpoint requires
  /// numbers, so nulls fall back to conservative resting defaults.
  static Future<Map<String, dynamic>> logRppgSession({
    required double rmssd,
    double? meanTemp,
    double? meanEda,
    double? asi,
    required String sessionType,
    String? sessionQuality,
  }) async {
    // mean_temp/mean_eda are required numbers server-side; a phone camera
    // cannot measure them, so fall back to the conservative resting defaults
    // the capture screen already uses rather than failing validation.
    final body = <String, dynamic>{
      'rmssd': rmssd,
      'session_type': sessionType,
      'mean_temp': meanTemp ?? 33.5,
      'mean_eda': meanEda ?? 0.5,
    };
    if (asi != null) body['asi'] = asi;
    if (sessionQuality != null) body['session_quality'] = sessionQuality;
    final r = await _authedPost('/rppg/session', body);
    debugPrint('>>> logRppgSession: ${r.statusCode}');
    return _decode(r);
  }

  /// GET /rppg/sessions?limit=30
  static Future<Map<String, dynamic>> getRppgSessions({int limit = 30}) async =>
      _decode(await _authedGet('/rppg/sessions?limit=$limit'));

  /// POST /rppg/predict/metabolic-cardio
  static Future<Map<String, dynamic>> predictRppgMetabolicCardio() async {
    final r = await _authedPost('/rppg/predict/metabolic-cardio', {});
    debugPrint('>>> predictRppgMetabolicCardio: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /rppg/predict/stress-reproductive
  static Future<Map<String, dynamic>> predictRppgStressReproductive() async {
    final r = await _authedPost('/rppg/predict/stress-reproductive', {});
    debugPrint('>>> predictRppgStressReproductive: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /rppg/predict/anomaly
  static Future<Map<String, dynamic>> predictRppgAnomaly() async {
    final r = await _authedPost('/rppg/predict/anomaly', {});
    debugPrint('>>> predictRppgAnomaly: ${r.statusCode}');
    return _decode(r);
  }

  // ── rPPG V8 ─────────────────────────────────────────────────────────────

  /// GET /rppg-v8/sessions
  static Future<Map<String, dynamic>> getRppgV8Sessions() async {
    final r = await _authedGet('/rppg-v8/sessions');
    debugPrint('>>> getRppgV8Sessions: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /rppg-v8/session — raw physiological metrics from a passive
  /// sensing capture. The V8 model requires all of these fields.
  static Future<Map<String, dynamic>> logRppgV8Session({
    required double rmssd,
    required double hf,
    required double lfHfRatio,
    required double heartRate,
    required double hrv,
    required double estimatedSpo2,
    required double skinTemperature,
    required double meanEda,
    required double meanTemp,
    double? asi,
    String sessionType = 'checkin',
    String? sessionQuality,
    double? signalQuality,
    double? respiratoryRate,
    double? hrTrend,
    double? rmssdTrend,
    double? ac,
    double? dc,
    double? acDcRatio,
    double? pulseAmplitude,
  }) async {
    final body = <String, dynamic>{
      'rmssd': rmssd,
      'hf': hf,
      if (signalQuality != null) 'signal_quality': signalQuality.clamp(0, 100),
      if (respiratoryRate != null) 'respiratory_rate': respiratoryRate,
      if (hrTrend != null) 'hr_trend': hrTrend,
      if (rmssdTrend != null) 'rmssd_trend': rmssdTrend,
      if (ac != null) 'ac': ac,
      if (dc != null) 'dc': dc,
      if (acDcRatio != null) 'ac_dc_ratio': acDcRatio,
      if (pulseAmplitude != null) 'pulse_amplitude': pulseAmplitude,
      if (asi != null) 'asi': asi.clamp(0.0, 2.0),
      'lf_hf_ratio': lfHfRatio,
      'heart_rate': heartRate,
      'hrv': hrv,
      'estimated_spo2': estimatedSpo2,
      'skin_temperature': skinTemperature,
      'mean_eda': meanEda,
      'mean_temp': meanTemp,
      'session_type': sessionType,
    };
    if (sessionQuality != null) body['session_quality'] = sessionQuality;
    final r = await _authedPost('/rppg-v8/session', body);
    debugPrint('>>> logRppgV8Session: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /rppg-v8/predict — regression scores + mood classification
  static Future<Map<String, dynamic>> predictRppgV8() async {
    final r = await _authedPost('/rppg-v8/predict', {});
    debugPrint('>>> predictRppgV8: ${r.statusCode}');
    return _decode(r);
  }

  /// Combines GET /rppg-v8/sessions + POST /rppg-v8/predict into a single
  /// response for the Passive Sensing screen.
  static Future<Map<String, dynamic>> getPassiveSensingSummary() async {
    try {
      // Sessions and predict are independent — run them together instead of
      // paying two serial round-trips through the proxy.
      final pair = await Future.wait([getRppgV8Sessions(), predictRppgV8()]);
      final sessionsRes = pair[0];
      final predictRes = pair[1];

      // GET /rppg-v8/sessions returns data as either a List directly,
      // or a Map with a "sessions" key (like the legacy endpoint).
      List<dynamic> sessionsData = [];
      if (ApiService.isSuccess(sessionsRes)) {
        final raw = sessionsRes['data'];
        if (raw is List) {
          sessionsData = raw;
        } else if (raw is Map) {
          sessionsData = (raw['sessions'] as List?) ?? [];
        }
      }
      final sessions =
          sessionsData.map((e) => Map<String, dynamic>.from(e as Map)).toList();

      Map<String, dynamic>? regression;
      Map<String, dynamic>? risk;
      Map<String, dynamic>? moodCheck;
      Map<String, dynamic>? deepLearning;
      Map<String, dynamic>? featureVector;
      Map<String, dynamic>? latestSessionMetrics;
      int nSessions = 0;

      if (ApiService.isSuccess(predictRes)) {
        final pData = (predictRes['data'] as Map<String, dynamic>?) ?? {};
        debugPrint('>>> predictRppgV8 data keys: ${pData.keys}');
        regression = pData['regression'] as Map<String, dynamic>?;
        risk = pData['risk'] as Map<String, dynamic>?;
        moodCheck = pData['mood_check'] as Map<String, dynamic>?;
        deepLearning = pData['deep_learning'] as Map<String, dynamic>?;
        featureVector = pData['feature_vector'] as Map<String, dynamic>?;
        latestSessionMetrics =
            pData['latest_session'] as Map<String, dynamic>? ??
                pData['session'] as Map<String, dynamic>?;
        nSessions = (pData['nSessions'] as num?)?.toInt() ??
            (pData['n_sessions'] as num?)?.toInt() ??
            0;
      } else {
        debugPrint('>>> predictRppgV8 FAILED: $predictRes');
      }

      return {
        '_statusCode': 200,
        'success': true,
        'data': {
          'sessions': sessions,
          'regression': regression,
          'risk': risk,
          'mood_check': moodCheck,
          'deep_learning': deepLearning,
          'feature_vector': featureVector,
          'latest_session_metrics': latestSessionMetrics,
          'nSessions': nSessions,
        },
      };
    } catch (e) {
      debugPrint('>>> getPassiveSensingSummary error: $e');
      return {'_statusCode': 500, 'success': false};
    }
  }

  // ── COMPREHENSIVE PREDICTION ──────────────────────────────────────────────

  /// GET /predictions/comprehensive/
  static Future<Map<String, dynamic>> getComprehensivePrediction() async {
    final r = await _authedGet('/predictions/comprehensive/');
    debugPrint('>>> getComprehensivePrediction: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /predictions/comprehensive/  — triggers re-computation
  static Future<Map<String, dynamic>> triggerComprehensivePrediction() async {
    final r = await _authedPost('/predictions/comprehensive/', {});
    debugPrint('>>> triggerComprehensivePrediction: ${r.statusCode}');
    return _decode(r);
  }

  /// GET /predictions/pcos/
  static Future<Map<String, dynamic>> getPcosRiskScore() async {
    final r = await _authedGet('/predictions/pcos/');
    debugPrint('>>> getPcosRiskScore: ${r.statusCode}');
    return _decode(r);
  }

  // ── ESCALATION ────────────────────────────────────────────────────────────

  /// POST /predictions/escalate/mood/
  static Future<Map<String, dynamic>> escalateMood(
      Map<String, dynamic> predictions) async {
    final r = await _authedPost(
        '/predictions/escalate/mood/', {'predictions': predictions});
    debugPrint('>>> escalateMood: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /predictions/escalate/menstrual/
  static Future<Map<String, dynamic>> escalateMenstrual(
      Map<String, dynamic> predictions,
      Map<String, bool> criterionFlags) async {
    final r = await _authedPost('/predictions/escalate/menstrual/', {
      'predictions': predictions,
      'criterion_flags': criterionFlags,
    });
    debugPrint('>>> escalateMenstrual: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /predictions/escalate/rppg/
  static Future<Map<String, dynamic>> escalateRppg(
      Map<String, dynamic> predictions) async {
    final r = await _authedPost(
        '/predictions/escalate/rppg/', {'predictions': predictions});
    debugPrint('>>> escalateRppg: ${r.statusCode}');
    return _decode(r);
  }

  // ── MENSTRUAL CYCLE ───────────────────────────────────────────────────────

  /// POST /menstrual/log-cycle
  static Future<Map<String, dynamic>> logMenstrualCycle({
    required String periodStartDate,
    required String periodEndDate,
    required List<int> bleedingScores,
    required bool hasOvulationPeak,
    required bool unusualBleeding,
    int? rppgOvulationDay,
  }) async {
    final body = <String, dynamic>{
      'period_start_date': periodStartDate,
      'period_end_date': periodEndDate,
      'bleeding_scores': bleedingScores,
      'has_ovulation_peak': hasOvulationPeak,
      'unusual_bleeding': unusualBleeding,
    };
    if (rppgOvulationDay != null) body['rppg_ovulation_day'] = rppgOvulationDay;
    final r = await _authedPost('/menstrual/log-cycle', body);
    debugPrint('>>> logMenstrualCycle: ${r.statusCode}');
    return _decode(r);
  }

  /// GET /menstrual/history
  static Future<Map<String, dynamic>> getMenstrualHistory() async {
    final r = await _authedGet('/menstrual/history');
    debugPrint('>>> getMenstrualHistory: ${r.statusCode}');
    return _decode(r);
  }

  /// PUT /menstrual/cycles/{id} — same body shape as logMenstrualCycle.
  static Future<Map<String, dynamic>> updateMenstrualCycle({
    required String cycleId,
    required String periodStartDate,
    required String periodEndDate,
    required List<int> bleedingScores,
    required bool hasOvulationPeak,
    required bool unusualBleeding,
    int? rppgOvulationDay,
  }) async {
    final body = <String, dynamic>{
      'period_start_date': periodStartDate,
      'period_end_date': periodEndDate,
      'bleeding_scores': bleedingScores,
      'has_ovulation_peak': hasOvulationPeak,
      'unusual_bleeding': unusualBleeding,
    };
    if (rppgOvulationDay != null) body['rppg_ovulation_day'] = rppgOvulationDay;
    final r = await _authedPut('/menstrual/cycles/$cycleId', body);
    debugPrint('>>> updateMenstrualCycle: ${r.statusCode}');
    return _decode(r);
  }

  /// DELETE /menstrual/cycles/{id}
  static Future<Map<String, dynamic>> deleteMenstrualCycle(
      String cycleId) async {
    final r = await _authedDelete('/menstrual/cycles/$cycleId');
    debugPrint('>>> deleteMenstrualCycle: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /menstrual/predict
  static Future<Map<String, dynamic>> runMenstrualPrediction() async {
    final r = await _authedPost('/menstrual/predict', {});
    debugPrint('>>> runMenstrualPrediction: ${r.statusCode}');
    return _decode(r);
  }

  // ── MOOD & COGNITIVE ──────────────────────────────────────────────────────

  /// POST /mood/log/phq4
  static Future<Map<String, dynamic>> logPHQ4({
    required int item1,
    required int item2,
    required int item3,
    required int item4,
    required String logDate,
  }) async =>
      _decode(await _authedPost('/mood/log/phq4', {
        'phq4_item1': item1,
        'phq4_item2': item2,
        'phq4_item3': item3,
        'phq4_item4': item4,
        'log_date': logDate,
      }));

  /// POST /mood/log/affect
  static Future<Map<String, dynamic>> logAffect({
    required int valence,
    required int arousal,
    required String logDate,
    int? moodCheckValence,
  }) async =>
      _decode(await _authedPost('/mood/log/affect', {
        'affect_valence': valence,
        'affect_arousal': arousal,
        if (moodCheckValence != null) 'mood_check_valence': moodCheckValence,
        'log_date': logDate,
      }));

  /// POST /mood/log/focus
  static Future<Map<String, dynamic>> logFocus({
    required int focusScore,
    required int memoryScore,
    required int mentalFatigue,
    required String logDate,
  }) async {
    final body = {
      'focus_score': focusScore,
      'memory_score': memoryScore,
      'mental_fatigue': mentalFatigue,
      'log_date': logDate,
    };
    final r = await _authedPost('/mood/log/focus', body);
    debugPrint(
        '>>> POST /mood/log/focus status: ${r.statusCode}${kDebugMode ? ' body: ${r.body}' : ''}');
    return _decode(r);
  }

  /// POST /mood/log/sleep
  static Future<Map<String, dynamic>> logSleep({
    required int sleepSatisfaction,
    required double hoursSlept,
    required String logDate,
  }) async {
    final body = {
      'sleep_quality': sleepSatisfaction,
      'hours_slept': hoursSlept,
      'log_date': logDate,
    };
    final r = await _authedPost('/mood/log/sleep', body);
    debugPrint(
        '>>> POST /mood/log/sleep status: ${r.statusCode}${kDebugMode ? ' body: ${r.body}' : ''}');
    return _decode(r);
  }

  /// Logs a full mood snapshot via the atomic endpoint
  /// POST /mood/log/complete (single DB write + derived scores server-side).
  /// Field names/ranges mirror the Node.js Joi schema; values are clamped
  /// into range so partially-derived check-in data can't 422 the request.
  static Future<Map<String, dynamic>> logCompleteMood({
    required int phq4Item1,
    required int phq4Item2,
    required int phq4Item3,
    required int phq4Item4,
    required int affectValence,
    required int affectArousal,
    required int focusScore,
    required int memoryScore,
    required int mentalFatigue,
    required int sleepSatisfaction,
    required double hoursSlept,
    required String logDate,
  }) async {
    int clamp10(int v) => v.clamp(1, 10);
    final body = {
      'phq4_item1': phq4Item1.clamp(0, 3),
      'phq4_item2': phq4Item2.clamp(0, 3),
      'phq4_item3': phq4Item3.clamp(0, 3),
      'phq4_item4': phq4Item4.clamp(0, 3),
      'affect_valence': affectValence.clamp(1, 10),
      'affect_arousal': affectArousal.clamp(1, 10),
      'focus_score': clamp10(focusScore),
      'memory_score': clamp10(memoryScore),
      'mental_fatigue': clamp10(mentalFatigue),
      'sleep_quality': clamp10(sleepSatisfaction),
      'hours_slept': hoursSlept.clamp(0.0, 12.0),
      'log_date': logDate,
    };
    final r = await _authedPost('/mood/log/complete', body);
    debugPrint(
        '>>> POST /mood/log/complete status: ${r.statusCode}${kDebugMode ? ' body: ${r.body}' : ''}');
    return _decode(r);
  }

  /// GET /mood/history?limit=30
  static Future<Map<String, dynamic>> getMoodHistory({int limit = 30}) async =>
      _decode(await _authedGet('/mood/history?limit=$limit'));

  /// GET /mood/predict
  static Future<Map<String, dynamic>> getMoodPredictions() async {
    final r = await _authedGet('/mood/predict');
    debugPrint('>>> getMoodPredictions: ${r.statusCode}');
    return _decode(r);
  }

  /// GET /mood/tool-logs — last-submission timestamps per daily tool
  /// (affect/focus/phq4/sleep) so cooldown timers sync across devices.
  static Future<Map<String, dynamic>> getMoodToolLogs() async =>
      _decode(await _authedGet('/mood/tool-logs'));

  /// GET /mood/predictions/latest
  static Future<Map<String, dynamic>> getLatestMoodPredictions() async =>
      _decode(await _authedGet('/mood/predictions/latest'));

  // ── MOOD PREDICTIONS ──────────────────────────────────────────────────────

  /// POST /mood/predict/mental-health
  static Future<Map<String, dynamic>> predictMentalHealth() async {
    final r = await _authedPost('/mood/predict/mental-health', {});
    debugPrint('>>> predictMentalHealth: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /mood/predict/metabolic
  static Future<Map<String, dynamic>> predictMetabolic() async {
    final r = await _authedPost('/mood/predict/metabolic', {});
    debugPrint('>>> predictMetabolic: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /mood/predict/cardio-neuro
  static Future<Map<String, dynamic>> predictCardioNeuro() async {
    final r = await _authedPost('/mood/predict/cardio-neuro', {});
    debugPrint('>>> predictCardioNeuro: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /mood/predict/reproductive
  static Future<Map<String, dynamic>> predictReproductive() async =>
      _decode(await _authedPost('/mood/predict/reproductive', {}));

  // ── LEGACY / NAMED PREDICTION ENDPOINTS ──────────────────────────────────

  /// GET /predictions/latest/
  static Future<Map<String, dynamic>> getLatestPrediction() async {
    final r = await _authedGet('/predictions/latest/');
    return _decode(r);
  }

  /// GET /predictions/comprehensive/history/?page=&page_size=
  static Future<Map<String, dynamic>> getComprehensiveHistory(
      {int page = 1, int pageSize = 100}) async {
    final r = await _authedGet(
        '/predictions/comprehensive/history/?page=$page&page_size=$pageSize');
    debugPrint('>>> getComprehensiveHistory: ${r.statusCode}');
    return _decode(r);
  }

  /// GET /predictions/<id>/features/
  static Future<Map<String, dynamic>> getPredictionFeatures(String id) async =>
      _decode(await _authedGet('/predictions/$id/features/'));

  // ── CHAT / PHC ────────────────────────────────────────────────────────────

  /// GET /chat/conversations/
  static Future<Map<String, dynamic>> getConversations() async {
    final r = await _authedGet('/chat/conversations/');
    return _decode(r);
  }

  /// GET /chat/conversations/<id>/messages/
  static Future<Map<String, dynamic>> getPHCMessages(
      String conversationId) async {
    final r = await _authedGet('/chat/conversations/$conversationId/messages/');
    return _decode(r);
  }

  /// POST /chat/patient-conversations/<id>/send/
  static Future<Map<String, dynamic>> sendPHCMessage(
      String conversationId, String message) async {
    final r = await _authedPost(
        '/chat/patient-conversations/$conversationId/send/', {'body': message});
    return _decode(r);
  }

  // ── SUBSCRIPTIONS ─────────────────────────────────────────────────────────

  /// GET /subscriptions/status/ — current user's plan/trial state.
  static Future<Map<String, dynamic>> getSubscriptionStatus() async =>
      _decode(await _authedGet('/subscriptions/status/'));

  /// POST /subscriptions/start-trial/ — activates the free trial.
  static Future<Map<String, dynamic>> startTrial() async =>
      _decode(await _authedPost('/subscriptions/start-trial/', {}));

  /// POST /subscriptions/initiate/ — starts a Paystack payment for a plan.
  /// Contract: { "plan": "basic"|"premium", "callback_url": "<deep link>" }.
  static Future<Map<String, dynamic>> initiatePayment({
    required String plan,
    String? callbackUrl,
  }) async =>
      _decode(await _authedPost('/subscriptions/initiate/', {
        'plan': plan,
        if (callbackUrl != null && callbackUrl.isNotEmpty)
          'callback_url': callbackUrl,
      }));

  /// POST /subscriptions/verify/ — confirms a Paystack payment by reference.
  static Future<Map<String, dynamic>> verifyPayment({
    required String reference,
  }) async =>
      _decode(await _authedPost(
          '/subscriptions/verify/', {'reference': reference}));

  // ── NOTIFICATIONS ─────────────────────────────────────────────────────────

  /// GET /notifications/  or  /notifications/?unread_only=true
  static Future<Map<String, dynamic>> getNotifications(
          {bool unreadOnly = false}) async =>
      _decode(await _authedGet(
          unreadOnly ? '/notifications/?unread_only=true' : '/notifications/'));

  /// GET /notifications/unread-count/
  static Future<Map<String, dynamic>> getUnreadNotificationsCount() async =>
      _decode(await _authedGet('/notifications/unread-count/'));

  /// PATCH /notifications/<uuid>/read/
  static Future<Map<String, dynamic>> markNotificationRead(String id) async =>
      _decode(await _authedPatch('/notifications/$id/read/', {}));

  /// PATCH /notifications/mark-all-read/
  static Future<Map<String, dynamic>> markAllNotificationsRead() async =>
      _decode(await _authedPatch('/notifications/mark-all-read/', {}));

  /// DELETE /notifications/<id>/
  static Future<Map<String, dynamic>> deleteNotification(String id) async =>
      _decode(await _authedDelete('/notifications/$id/'));

  /// POST /notifications/push-subscribe/
  static Future<Map<String, dynamic>> subscribePush(
          Map<String, dynamic> subscription) async =>
      _decode(
          await _authedPost('/notifications/push-subscribe/', subscription));

  /// DELETE /notifications/push-unsubscribe/
  static Future<Map<String, dynamic>> unsubscribePush(
      {Map<String, dynamic>? body}) async {
    final r = await http
        .delete(
          Uri.parse('$_base/notifications/push-unsubscribe/'),
          headers: await _authHeaders(),
          body: body == null ? null : jsonEncode(body),
        )
        .timeout(_timeout);
    debugPrint('>>> unsubscribePush: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /settings/privacy/export/
  static Future<Map<String, dynamic>> exportData() async {
    final r = await _authedPost('/settings/privacy/export/', {});
    debugPrint('>>> exportData: ${r.statusCode}');
    return _decode(r);
  }

  /// DELETE /settings/privacy/delete-account/
  static Future<Map<String, dynamic>> deleteAccount(
      {required String password}) async {
    final r = await http
        .delete(
          Uri.parse('$_base/settings/privacy/delete-account/'),
          headers: await _authHeaders(),
          body: jsonEncode({'password': password}),
        )
        .timeout(_timeout);
    debugPrint('>>> deleteAccount: ${r.statusCode}');
    return _decode(r);
  }

  // ── LAB RESULTS (/direct/) ────────────────────────────────────────────────

  /// GET /direct/lab-results/ — up to 100 recent saved records.
  static Future<Map<String, dynamic>> getLabResults() async {
    final r = await _authedGet('/direct/lab-results/');
    debugPrint('>>> getLabResults: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /direct/lab-results/ — save reviewed values. [values] keys must be
  /// from the supported set (lh, fsh, amh, testosterone, dheas, glucose,
  /// fasting_insulin, hba1c, tsh); [documentId] links an uploaded report;
  /// [context] carries optional per-test clinical context (cycle_day,
  /// fasting_confirmed, pregnant, hormonal_contraception, metformin,
  /// cycle_irregular, symptoms, other_medication).
  static Future<Map<String, dynamic>> saveLabResults({
    required Map<String, double> values,
    String? resultDate,
    String? documentId,
    Map<String, dynamic>? context,
  }) async {
    final body = <String, dynamic>{'values': values};
    if (resultDate != null && resultDate.isNotEmpty) {
      body['result_date'] = resultDate;
    }
    if (documentId != null && documentId.isNotEmpty) {
      body['document_id'] = documentId;
    }
    if (context != null && context.isNotEmpty) {
      body['context'] = context;
    }
    final r = await _authedPost('/direct/lab-results/', body);
    debugPrint('>>> saveLabResults: ${r.statusCode}');
    return _decode(r);
  }

  /// POST /direct/lab-documents/ — multipart upload (PDF/JPG/PNG, ≤10 MB).
  /// Returns the document record incl. extracted_values for review.
  static Future<Map<String, dynamic>> uploadLabDocument(String filePath) async {
    final generation = _sessionGeneration;
    Future<http.Response> send() async {
      final req = http.MultipartRequest(
          'POST', Uri.parse('$_base/direct/lab-documents/'));
      final token = await getAccessToken();
      if (token != null) req.headers['Authorization'] = 'Bearer $token';
      req.files.add(await http.MultipartFile.fromPath('file', filePath));
      final streamed = await req.send().timeout(_timeout);
      return http.Response.fromStream(streamed);
    }

    var r = await send();
    if (generation != _sessionGeneration)
      return _decode(http.Response('{}', 401));
    if (r.statusCode == 401) {
      final outcome = await refreshSession();
      if (generation != _sessionGeneration) {
        return _decode(http.Response('{}', 401));
      }
      if (outcome == _RefreshOutcome.success) {
        r = await send();
      } else if (outcome == _RefreshOutcome.revoked) {
        await clearTokens(notifySessionExpired: true);
      }
    }
    debugPrint('>>> uploadLabDocument: ${r.statusCode}');
    return _decode(r);
  }

  // ── PHC / CENTRES ─────────────────────────────────────────────────────────

  /// GET /centers/phc/?state=<state>&lga=<lga>
  static Future<Map<String, dynamic>> getPhcList({
    required String state,
    String lga = '',
  }) async {
    var path = '/centers/phc/?state=${Uri.encodeQueryComponent(state)}';
    if (lga.trim().isNotEmpty) {
      path += '&lga=${Uri.encodeQueryComponent(lga.trim())}';
    }
    // Endpoint is AllowAny, but _authedGet adds retry/401-refresh handling —
    // both callers (onboarding, referral) are authenticated anyway.
    return _decode(await _authedGet(path));
  }

  /// GET /centers/lga/ — canonical states + LGAs for onboarding dropdowns.
  /// Response envelope: { data: { states: [{ state_name, lgas: [{ name }] }] } }
  static Future<Map<String, dynamic>> getLgaStates() async {
    return _decode(await _authedGet('/centers/lga/'));
  }

  // ── DIRECT PATIENT: emergency hospital picker (onboarding step 7) ──────────

  /// GET /direct/status/ → { is_direct, onboarding_step, ... }
  static Future<Map<String, dynamic>> getDirectStatus() async {
    final res = await _decode(await _authedGet('/direct/status/'));
    final data = res['data'];
    return data is Map<String, dynamic> ? data : const {};
  }

  /// GET /direct/hospitals/?state_name=&lga_name=&search=&page=&page_size=
  /// Envelope: { data: { count, results: [...] }, meta: { count, ... } }
  static Future<Map<String, dynamic>> listDirectHospitals({
    String stateName = '',
    String lgaName = '',
    String search = '',
    int page = 1,
    int pageSize = 20,
  }) async {
    var path = '/direct/hospitals/?page=$page&page_size=$pageSize';
    if (stateName.isNotEmpty) {
      path += '&state_name=${Uri.encodeQueryComponent(stateName)}';
    }
    if (lgaName.isNotEmpty) {
      path += '&lga_name=${Uri.encodeQueryComponent(lgaName)}';
    }
    if (search.isNotEmpty) {
      path += '&search=${Uri.encodeQueryComponent(search)}';
    }
    final res = await _decode(await _authedGet(path));
    final data = res['data'];
    final meta = res['meta'];
    List<dynamic> results = const [];
    int count = 0;
    if (data is Map && data['results'] is List) {
      results = data['results'] as List;
      count = (data['count'] as num?)?.toInt() ?? results.length;
    } else if (data is List) {
      results = data;
      count = results.length;
    }
    if (meta is Map && meta['count'] != null) {
      count = (meta['count'] as num).toInt();
    }
    return {'count': count, 'results': results};
  }

  /// GET /direct/emergency-hospitals/ → { data: [pick, ...] }
  static Future<List<Map<String, dynamic>>> getEmergencyHospitals() async {
    final res = await _decode(await _authedGet('/direct/emergency-hospitals/'));
    final data = res['data'];
    if (data is List) {
      return data.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    }
    return const [];
  }

  /// PUT /direct/emergency-hospitals/  body: { hospital_ids: [int, ...] }
  static Future<Map<String, dynamic>> updateEmergencyHospitals(
      List<int> hospitalIds) async {
    return _decode(await _authedPut(
        '/direct/emergency-hospitals/', {'hospital_ids': hospitalIds}));
  }

  /// POST /direct/complete/ — requires ≥1 emergency hospital pick.
  static Future<Map<String, dynamic>> completeDirectOnboarding() async {
    return _decode(await _authedPost('/direct/complete/', {}));
  }

  /// POST /centers/change-request/
  static Future<Map<String, dynamic>> submitChangeRequest({
    required String requestType,
    String? requestedHcc,
    required String description,
  }) async {
    final body = <String, dynamic>{
      'request_type': requestType,
      'description': description,
    };
    if (requestedHcc != null && requestedHcc.isNotEmpty) {
      body['requested_hcc'] = requestedHcc;
    }
    return _decode(await _authedPost('/centers/change-request/', body));
  }

  /// GET /centers/change-request/
  static Future<Map<String, dynamic>> getChangeRequests() async =>
      _decode(await _authedGet('/centers/change-request/'));

  // ── SETTINGS ──────────────────────────────────────────────────────────────

  /// GET /settings/notifications/
  static Future<Map<String, dynamic>> getNotificationSettings() async =>
      _decode(await _authedGet('/settings/notifications/'));

  /// PATCH /settings/notifications/
  static Future<Map<String, dynamic>> updateNotificationSettings(
          Map<String, dynamic> body) async =>
      _decode(await _authedPatch('/settings/notifications/', body));

  /// GET /settings/privacy/
  static Future<Map<String, dynamic>> getPrivacySettings() async =>
      _decode(await _authedGet('/settings/privacy/'));

  /// PATCH /settings/privacy/
  static Future<Map<String, dynamic>> updatePrivacySettings(
          Map<String, dynamic> body) async =>
      _decode(await _authedPatch('/settings/privacy/', body));

  /// GET /settings/devices/
  static Future<Map<String, dynamic>> getConnectedDevices() async =>
      _decode(await _authedGet('/settings/devices/'));

  /// POST /settings/devices/
  static Future<Map<String, dynamic>> connectDevice({
    required String deviceType,
    String deviceName = '',
    String syncFrequency = '15min',
  }) async {
    final body = <String, dynamic>{
      'device_type': deviceType,
      'sync_frequency': syncFrequency,
    };
    if (deviceName.isNotEmpty) body['device_name'] = deviceName;
    return _decode(await _authedPost('/settings/devices/', body));
  }

  /// POST /settings/devices/<id>/sync/
  static Future<Map<String, dynamic>> syncDevice(String id) async =>
      _decode(await _authedPost('/settings/devices/$id/sync/', {}));

  /// DELETE /settings/devices/<id>/
  static Future<Map<String, dynamic>> disconnectDevice(String id) async =>
      _decode(await _authedDelete('/settings/devices/$id/'));

  // ── HELPERS ───────────────────────────────────────────────────────────────

  static String get todayIso {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
  }

  // SEVERITY BUCKETS — FIXED
  // Previously: <=0.19 Minimal, <=0.39 Mild, ... This put an exact 0.20
  // risk score (which the UI rounds and displays as "20%") one bucket too
  // high, labelling it "Mild" — while the web dashboard, whose display
  // rounds the same underlying score to "20%", labels it "Minimal". The
  // web's buckets are inclusive on round-number boundaries (0-20 Minimal,
  // 21-40 Mild, 41-60 Moderate, 61-80 Severe, 81-100 Extreme), so the
  // thresholds below are bumped by 0.01 to match — this is what fixes the
  // "Cardiovascular Health Condition shows Mild at 20% on mobile but Minimal on
  // web" mismatch.
  static String getSeverityLevel(double riskScore) {
    if (riskScore <= 0.20) return 'Minimal';
    if (riskScore <= 0.40) return 'Mild';
    if (riskScore <= 0.60) return 'Moderate';
    if (riskScore <= 0.80) return 'Severe';
    return 'Extreme';
  }

  static Color getSeverityColor(String severity) {
    switch (severity) {
      case 'Minimal':
        return AppColors.riskLow;
      case 'Mild':
        return AppColors.riskLow;
      case 'Moderate':
        return AppColors.warningAmber;
      case 'Severe':
        return AppColors.riskHigh;
      case 'Extreme':
        return AppColors.riskCritical;
      default:
        return Colors.grey;
    }
  }

  static DateTime? parseApiDateOnly(String? raw) {
    if (raw == null || raw.length < 10) return null;
    final datePart = raw.substring(0, 10);
    final parts = datePart.split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  // ── RMSSD INTERPRETATION ─────────────────────────────────────────────────
  // RMSSD is a distinct metric from SDNN ("HRV") — it specifically reflects
  // short-term / parasympathetic (vagal) variability, and needs its own
  // scale + label wherever it's shown, never treated as interchangeable
  // with SDNN.
  //
  //   >=50 : Normal / Excellent
  //   >=40 : Slightly Reduced / Very Good
  //   >=30 : Moderately Reduced / Good
  //   >=20 : Low
  //   >=10 : Very Low
  //   >=0  : Extremely Low
  static String getRmssdStatus(double rmssd) {
    if (rmssd >= 50) return 'Normal / Excellent';
    if (rmssd >= 40) return 'Slightly Reduced / Very Good';
    if (rmssd >= 30) return 'Moderately Reduced / Good';
    if (rmssd >= 20) return 'Low';
    if (rmssd >= 10) return 'Very Low';
    return 'Extremely Low';
  }

  static String getRmssdDescription(double rmssd) {
    if (rmssd >= 50) return 'Excellent parasympathetic (vagal) tone';
    if (rmssd >= 40) return 'Very good variability';
    if (rmssd >= 30) return 'Good variability';
    if (rmssd >= 20) return 'Reduced variability — worth monitoring';
    if (rmssd >= 10) return 'Very low — possible high stress or fatigue';
    return 'Extremely low — possible high stress or fatigue';
  }

  static Color getRmssdColor(double rmssd) {
    if (rmssd >= 50) return AppColors.riskLow;
    if (rmssd >= 40) return AppColors.riskLow;
    if (rmssd >= 30) return AppColors.riskModerate;
    if (rmssd >= 20) return AppColors.riskHigh;
    return AppColors.riskCritical;
  }
}
