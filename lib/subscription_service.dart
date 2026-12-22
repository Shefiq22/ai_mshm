import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_service.dart';

/// Parsed view of GET /subscriptions/status/ `data`.
///
/// Gate semantics (mirrors the web SubscriptionGate):
///  - hard gate  → [isActive] must be true
///  - soft gate  → [hasPremiumAccess] must be true
///  - trial      → [isTrial] && ![trialActivated] prompts start-trial
class SubscriptionStatus {
  final String plan; // 'trial' | 'basic' | 'premium'
  final String status; // 'active' | 'expired' | 'cancelled'
  final bool trialActivated;
  final bool isActive;
  final bool isTrial;
  final bool hasPremiumAccess;
  final int daysRemaining;

  const SubscriptionStatus({
    required this.plan,
    required this.status,
    required this.trialActivated,
    required this.isActive,
    required this.isTrial,
    required this.hasPremiumAccess,
    required this.daysRemaining,
  });

  factory SubscriptionStatus.fromJson(Map<String, dynamic> d) {
    final plan = (d['plan'] as String? ?? 'trial').toLowerCase();
    final isActive = d['is_active'] == true;
    final hasPremium = d['has_premium_access'] == true;
    return SubscriptionStatus(
      plan: plan,
      status: (d['status'] as String? ?? '').toLowerCase(),
      trialActivated: d['trial_activated'] == true,
      isActive: isActive,
      isTrial: d['is_trial'] == true || plan == 'trial',
      hasPremiumAccess: hasPremium,
      daysRemaining: (d['days_remaining'] as num?)?.toInt() ?? 0,
    );
  }
}

/// In-memory + persisted cache of the subscription status.
///
/// Fetch is non-blocking for app start: callers read the cached value
/// instantly (persisted snapshot survives process death) and refresh in the
/// background on login, app resume and after payment verification.
class SubscriptionService extends ChangeNotifier {
  SubscriptionService._();
  static final SubscriptionService instance = SubscriptionService._();

  static const _kCacheKey = 'subscription_status_cache';

  SubscriptionStatus? _status;
  bool _loading = false;
  Future<SubscriptionStatus?>? _inFlight;

  SubscriptionStatus? get status => _status;
  bool get isLoading => _loading;
  bool get hasCachedStatus => _status != null;

  /// Loads the persisted snapshot (call once at startup, before runApp or in
  /// splash). Never hits the network.
  Future<void> restoreCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kCacheKey);
      if (raw == null) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        _status = SubscriptionStatus.fromJson(decoded);
        notifyListeners();
      }
    } catch (_) {}
  }

  /// Returns the cached status, fetching from the API when absent.
  /// Returns null only when there is no cache AND the fetch failed —
  /// callers should fail open in that case (network outage must not lock
  /// users out of the app).
  Future<SubscriptionStatus?> ensureStatus() async {
    if (_status != null) return _status;
    return refresh();
  }

  /// Fetches GET /subscriptions/status/ and updates the cache.
  /// Keeps the previous cached value when the request fails. Concurrent
  /// callers share the same in-flight request instead of getting the stale
  /// cache back while the first refresh is still running.
  Future<SubscriptionStatus?> refresh() {
    final pending = _inFlight;
    if (pending != null) return pending;
    final future = _doRefresh().whenComplete(() => _inFlight = null);
    _inFlight = future;
    return future;
  }

  Future<SubscriptionStatus?> _doRefresh() async {
    if (_loading) return _status;
    _loading = true;
    notifyListeners();
    try {
      final res = await ApiService.getSubscriptionStatus();
      if (ApiService.isSuccess(res)) {
        final data = res['data'];
        if (data is Map<String, dynamic>) {
          _status = SubscriptionStatus.fromJson(data);
          notifyListeners();
          _persist();
        }
      }
    } catch (_) {
      // Offline / backend down — keep whatever we had.
    } finally {
      _loading = false;
      notifyListeners();
    }
    return _status;
  }

  /// Forces a network refresh regardless of cache age (app resume, post-login,
  /// post-payment). Returns the fresh status, or the stale cache on failure.
  Future<SubscriptionStatus?> refreshNow() => refresh();

  /// POST /subscriptions/start-trial/ then refresh.
  /// Returns true when the trial was activated (or already active).
  Future<bool> activateTrial() async {
    try {
      final res = await ApiService.startTrial();
      await refreshNow();
      return ApiService.isSuccess(res) ||
          (_status?.isActive ?? false);
    } catch (_) {
      return false;
    }
  }

  Future<void> _persist() async {
    final s = _status;
    if (s == null) return;
    try {
      // Rebuild a minimal map — fromJson accepts extra/missing keys safely.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          _kCacheKey,
          jsonEncode({
            'plan': s.plan,
            'status': s.status,
            'trial_activated': s.trialActivated,
            'is_active': s.isActive,
            'is_trial': s.isTrial,
            'has_premium_access': s.hasPremiumAccess,
            'days_remaining': s.daysRemaining,
          }));
    } catch (_) {}
  }

  /// Applies a 402 `subscription_inactive` payload: marks the cached status
  /// inactive immediately so route gates block without waiting for a refetch.
  /// The server is authoritative — trust its fields over the stale cache.
  void applyInactivePayload(Map<String, dynamic> data) {
    _status = SubscriptionStatus(
      plan: (data['plan'] as String? ?? _status?.plan ?? 'trial')
          .toLowerCase(),
      status:
          (data['subscription_status'] as String? ?? 'expired').toLowerCase(),
      trialActivated: _status?.trialActivated ?? false,
      isActive: false,
      isTrial: data['is_trial'] == true || (_status?.isTrial ?? false),
      hasPremiumAccess: false,
      daysRemaining: (data['days_remaining'] as num?)?.toInt() ?? 0,
    );
    notifyListeners();
    _persist();
  }

  /// Call on logout — the next account on this device must not inherit the
  /// previous user's plan state.
  Future<void> clear() async {
    _status = null;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kCacheKey);
    } catch (_) {}
  }
}
