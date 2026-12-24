import 'dart:convert';

import 'package:ai_mshm/api_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('restores a locally stored session without an app-imposed age limit',
      () async {
    FlutterSecureStorage.setMockInitialValues({
      'access_token': 'opaque-backend-token',
    });

    expect(await ApiService.ensureSessionValid(), isTrue);
  });

  test('does not consider an empty secure store authenticated', () async {
    FlutterSecureStorage.setMockInitialValues({});

    expect(await ApiService.ensureSessionValid(), isFalse);
  });

  test('reads cached profile only within the active account namespace',
      () async {
    const account = 'patient-a';
    const path = '/auth/me/';
    final cacheKey =
        'api_cache_${base64Url.encode(utf8.encode('$account\n$path'))}';
    FlutterSecureStorage.setMockInitialValues({
      'access_token': 'opaque-backend-token',
      'active_cache_account': account,
      cacheKey: jsonEncode({
        'success': true,
        'data': {'full_name': 'Patient A'},
      }),
    });

    final cached = await ApiService.getCached(path);
    expect(cached?['data']?['full_name'], 'Patient A');

    FlutterSecureStorage.setMockInitialValues({
      'access_token': 'opaque-backend-token',
      'active_cache_account': 'patient-b',
      cacheKey: jsonEncode({
        'success': true,
        'data': {'full_name': 'Patient A'},
      }),
    });
    expect(await ApiService.getCached(path), isNull);
  });
}
