import 'dart:async';
import 'package:flutter/material.dart';
import 'api_service.dart';

// ══════════════════════════════════════════════════════════════════════════════
// ── AppNotification model ─────────────────────────────────────────────────────
// ══════════════════════════════════════════════════════════════════════════════
enum NotificationType {
  riskAlert,
  checkinReminder,
  weeklyTool,
  periodPrediction,
  systemMessage,
  labResult,
  unknown,
}

NotificationType _typeFromString(String? s) {
  switch (s) {
    case 'risk_update':      return NotificationType.riskAlert;
    case 'checkin_reminder': return NotificationType.checkinReminder;
    case 'weekly_tool':      return NotificationType.weeklyTool;
    case 'period_alert':     return NotificationType.periodPrediction;
    case 'system':           return NotificationType.systemMessage;
    case 'lab_result':       return NotificationType.labResult;
    default:                 return NotificationType.unknown;
  }
}

class AppNotification {
  final String id;
  final String title;
  final String body;
  final NotificationType type;
  final DateTime timestamp;
  bool isRead;

  AppNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.type,
    required this.timestamp,
    this.isRead = false,
  });

  factory AppNotification.fromJson(Map<String, dynamic> json) {
    return AppNotification(
      id:        json['id'] as String? ?? '',
      title:     json['title'] as String? ?? '',
      body:      json['body'] as String? ?? '',
      type:      _typeFromString(json['notification_type'] as String?),
      timestamp: DateTime.tryParse(json['created_at'] as String? ?? '') ??
          DateTime.now(),
      isRead: json['is_read'] as bool? ?? false,
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// ── NotificationsProvider — InheritedNotifier for red-dot badge ───────────────
// ══════════════════════════════════════════════════════════════════════════════
class NotificationsProvider extends InheritedNotifier<NotificationsNotifier> {
  const NotificationsProvider({
    super.key,
    required NotificationsNotifier super.notifier,
    required super.child,
  });

  static NotificationsNotifier of(BuildContext context) {
    final provider = context
        .dependOnInheritedWidgetOfExactType<NotificationsProvider>();
    if (provider == null) {
      throw FlutterError(
        'NotificationsProvider.of() called with a context that does not '
        'contain a NotificationsProvider.\n'
        'Make sure NotificationsProvider wraps your MaterialApp in main.dart.',
      );
    }
    return provider.notifier!;
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// ── NotificationsNotifier — loads from API, mutates via API ──────────────────
// ══════════════════════════════════════════════════════════════════════════════
class NotificationsNotifier extends ChangeNotifier {
  NotificationsNotifier() {
    _socketSub = ApiService.socketEvents.listen(_onSocketMessage);
  }

  final List<AppNotification> _notifications = [];
  StreamSubscription<Map<String, dynamic>>? _socketSub;

  /// Guide §6: server-pushed notification events keep the badge in sync
  /// without polling.
  void _onSocketMessage(Map<String, dynamic> msg) {
    switch (msg['type']) {
      case 'unread_count':
      case 'new_notification':
      case 'marked_read':
      case 'all_marked_read':
        loadNotifications();
        break;
    }
  }

  @override
  void dispose() {
    _socketSub?.cancel();
    super.dispose();
  }

  bool _loading = false;
  bool get isLoading => _loading;

  List<AppNotification> get notifications =>
      List.unmodifiable(_notifications);

  int get unreadCount => _notifications.where((n) => !n.isRead).length;

  bool get hasUnread => unreadCount > 0;

  // ── Load from API ────────────────────────────────────────────────────────

  Future<void> loadNotifications() async {
    ApiService.connectSocket();
    _loading = true;
    notifyListeners();
    try {
      final result = await ApiService.getNotifications();
      if (ApiService.isSuccess(result)) {
        final data = result['data'] ?? result;
        List<dynamic> raw = [];
        if (data is Map) {
          raw = (data['results'] as List?) ??
              (data['notifications'] as List?) ?? [];
        } else if (data is List) {
          raw = data;
        }
        _notifications
          ..clear()
          ..addAll(raw
              .whereType<Map<String, dynamic>>()
              .map(AppNotification.fromJson));
      }
    } catch (e) {
      debugPrint('>>> loadNotifications error: $e');
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  // ── Mark single as read — PATCH /notifications/<uuid>/read/ ─────────────

  Future<void> markAsRead(String id) async {
    final index = _notifications.indexWhere((n) => n.id == id);
    if (index == -1 || _notifications[index].isRead) return;

    // Optimistic update
    _notifications[index].isRead = true;
    notifyListeners();

    try {
      await ApiService.markNotificationRead(id);
    } catch (e) {
      // Revert on failure
      debugPrint('>>> markAsRead error: $e');
      _notifications[index].isRead = false;
      notifyListeners();
    }
  }

  // ── Mark all as read — PATCH /notifications/mark-all-read/ ──────────────

  Future<void> markAllAsRead() async {
    final hadUnread = hasUnread;
    if (!hadUnread) return;

    // Optimistic update
    for (final n in _notifications) {
      n.isRead = true;
    }
    notifyListeners();

    try {
      await ApiService.markAllNotificationsRead();
    } catch (e) {
      debugPrint('>>> markAllAsRead error: $e');
      // Reload from server to restore correct state
      await loadNotifications();
    }
  }

  // ── Delete — DELETE /notifications/<id>/ ────────────────────────────────

  Future<void> deleteNotification(String id) async {
    final index = _notifications.indexWhere((n) => n.id == id);
    if (index == -1) return;

    final removed = _notifications.removeAt(index);
    notifyListeners();

    try {
      await ApiService.deleteNotification(id);
    } catch (e) {
      debugPrint('>>> deleteNotification error: $e');
      // Revert — re-insert at original position
      _notifications.insert(index, removed);
      notifyListeners();
    }
  }

  // ── Refresh unread count — GET /notifications/unread-count/ ─────────────

  Future<void> refreshUnreadCount() async {
    try {
      final result = await ApiService.getUnreadNotificationsCount();
      if (ApiService.isSuccess(result)) {
        final data = result['data'] ?? result;
        final count = (data['unread_count'] as num?)?.toInt() ?? 0;
        // If server count differs, reload full list
        if (count != unreadCount) {
          await loadNotifications();
        }
      }
    } catch (e) {
      debugPrint('>>> refreshUnreadCount error: $e');
    }
  }

  // ── Add locally (for push notifications received in-app) ────────────────

  void addNotification(AppNotification notification) {
    _notifications.insert(0, notification);
    notifyListeners();
  }

  void clearAll() {
    _notifications.clear();
    notifyListeners();
  }
}