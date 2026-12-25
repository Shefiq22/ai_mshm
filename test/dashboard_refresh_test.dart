import 'dart:collection';
import 'dart:convert';

import 'package:ai_mshm/api_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _path = '/checkin/today/';
final _cacheKey =
    'api_cache_${base64Url.encode(utf8.encode('patient-a\n$_path'))}';

String _status(String morning, {String? date}) => jsonEncode({
      'status': 'success',
      'data': {
        'date': date ?? ApiService.todayIso,
        'morning_status': morning,
        'evening_status': 'pending',
        'completeness_pct': morning == 'complete' ? 50 : 0,
        'streak_days': 1,
      },
    });

Map<String, String> _stored() => {
      'access_token': 'valid-test-access',
      'refresh_token': 'test-refresh',
      'active_cache_account': 'patient-a',
      _cacheKey: _status('pending'),
    };

// Exercise storage failures through the same secure-storage implementation
// used by the API tests, without introducing production injection hooks.
class _FailingCacheStore extends MapBase<String, String> {
  _FailingCacheStore(this.valuesByKey);
  final Map<String, String> valuesByKey;

  @override
  String? operator [](Object? key) => valuesByKey[key];
  @override
  void operator []=(String key, String value) {
    if (key.startsWith('api_cache_')) throw StateError('Storage unavailable');
    valuesByKey[key] = value;
  }

  @override
  Iterable<String> get keys => valuesByKey.keys;
  @override
  void clear() => valuesByKey.clear();
  @override
  String? remove(Object? key) => valuesByKey.remove(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues(_stored());
  });

  test('a cache write failure cannot replace a fresh response with saved data',
      () async {
    FlutterSecureStorage.setMockInitialValues(_FailingCacheStore(_stored()));
    final result = await http.runWithClient(
      ApiService.getTodayStatus,
      () => MockClient((_) async => http.Response(_status('complete'), 200)),
    );

    expect(result['data']['morning_status'], 'complete');
    expect(result['_fromCache'], isFalse);
  });

  test('retry after an outage replaces tagged cached data with fresh data',
      () async {
    var requests = 0;
    await http.runWithClient(() async {
      final saved = await ApiService.getTodayStatus();
      expect(saved['_fromCache'], isTrue);
      expect(saved['data']['morning_status'], 'pending');

      final fresh = await ApiService.getTodayStatus();
      expect(fresh['_fromCache'], isFalse);
      expect(fresh['data']['morning_status'], 'complete');
      final cached = await ApiService.getCached(_path);
      expect(cached?['data']['morning_status'], 'complete');
    }, () => MockClient((_) async {
          requests++;
          return requests == 1
              ? http.Response('{}', 503)
              : http.Response(_status('complete'), 200);
        }));
    expect(requests, 2);
  });

  test('yesterday completion is not restored as today during an outage',
      () async {
    FlutterSecureStorage.setMockInitialValues({
      ..._stored(),
      _cacheKey: _status('complete', date: '2000-01-01'),
    });
    expect(await ApiService.getCached(_path), isNull);
    final result = await http.runWithClient(
      ApiService.getTodayStatus,
      () => MockClient((_) async => http.Response('{}', 503)),
    );
    expect(ApiService.isSuccess(result), isFalse);
    expect(result['_statusCode'], 503);
  });

  test('401 refresh rotates credentials and retries before using saved data',
      () async {
    var gets = 0;
    var refreshes = 0;
    final result = await http.runWithClient(
      ApiService.getTodayStatus,
      () => MockClient((request) async {
        if (request.url.path.endsWith('/auth/token/refresh/')) {
          refreshes++;
          return http.Response(jsonEncode({
            'access': 'new-test-access',
            'refresh': 'new-test-refresh',
          }), 200);
        }
        gets++;
        if (gets == 1) return http.Response('{}', 401);
        expect(request.headers['Authorization'], 'Bearer new-test-access');
        return http.Response(_status('complete'), 200);
      }),
    );
    expect(result['data']['morning_status'], 'complete');
    expect(result['_fromCache'], isFalse);
    expect(refreshes, 1);
    expect(gets, 2);
    expect(await ApiService.getRefreshToken(), 'new-test-refresh');
  });

  test('concurrent check-in reads share one request', () async {
    var requests = 0;
    await http.runWithClient(() async {
      final results = await Future.wait([
        ApiService.getTodayStatus(),
        ApiService.getTodayStatus(),
        ApiService.getTodayStatus(),
      ]);
      expect(results.every(ApiService.isSuccess), isTrue);
    }, () => MockClient((_) async {
          requests++;
          await Future<void>.delayed(const Duration(milliseconds: 10));
          return http.Response(_status('complete'), 200);
        }));
    expect(requests, 1);
  });
}
