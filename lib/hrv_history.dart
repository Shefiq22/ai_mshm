import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Local, device-side history of HRV captures.
///
/// The capture screen writes every successful (saved) session here, and the
/// Passive Sensing screen renders it immediately — even when the backend is
/// cold-starting or the account has no server-side session history yet.
///
/// The key is account-scoped: [ApiService.clearTokens] removes it alongside
/// the other per-account SharedPreferences keys, so one account's history can
/// never leak into another account on the same device.
class HrvHistoryStore {
  static const String key = 'hrv_history';
  static const int maxEntries = 50;

  static Future<List<Map<String, dynamic>>> load() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final raw = prefs.getString(key) ?? '[]';
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> add(Map<String, dynamic> entry) async {
    final prefs = await SharedPreferences.getInstance();
    final list = await load();
    list.insert(0, entry);
    await prefs.setString(
      key,
      jsonEncode(list.take(maxEntries).toList()),
    );
  }

  /// Merges server sessions with locally stored ones, de-duplicating on
  /// timestamp + RMSSD so a session that appears in both places is shown
  /// once. Newest first.
  static List<Map<String, dynamic>> merge(
    List<Map<String, dynamic>> local,
    List<Map<String, dynamic>> server,
  ) {
    final seen = <String>{};
    final out = <Map<String, dynamic>>[];
    for (final s in [...server, ...local]) {
      final raw = s['at'] ?? s['capturedAt'] ?? s['created_at'] ??
          s['recorded_at'] ?? s['timestamp'];
      final stamp = raw is String ? raw : '';
      final rmssd = s['rmssd'];
      final rmssdKey = rmssd is num ? rmssd.toStringAsFixed(1) : '$rmssd';
      final id = '$stamp|$rmssdKey';
      if (stamp.isEmpty && rmssdKey == 'null') continue;
      if (!seen.add(id)) continue;
      out.add(s);
    }
    out.sort((a, b) {
      DateTime? dt(Map<String, dynamic> m) {
        final raw = m['at'] ?? m['capturedAt'] ?? m['created_at'] ??
            m['recorded_at'] ?? m['timestamp'];
        return raw is String ? DateTime.tryParse(raw) : null;
      }

      return (dt(b) ?? DateTime(0)).compareTo(dt(a) ?? DateTime(0));
    });
    return out;
  }
}
