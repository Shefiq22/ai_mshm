import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_mshm/api_service.dart';
import 'package:ai_mshm/subscription_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('402 subscription_inactive detection', () {
    test('isSubscriptionInactive matches tagged 402 envelope', () {
      final body = <String, dynamic>{
        '_statusCode': 402,
        '_subscriptionInactive': true,
        'status': 'error',
        'message': 'Your subscription is inactive',
        'data': {
          'code': 'subscription_inactive',
          'plan': 'trial',
          'subscription_status': 'expired',
          'is_trial': true,
          'days_remaining': 0,
        },
      };
      expect(ApiService.isSubscriptionInactive(body), isTrue);
    });

    test('isSubscriptionInactive detects untagged 402 with code', () {
      final body = <String, dynamic>{
        '_statusCode': 402,
        'data': {'code': 'subscription_inactive'},
      };
      expect(ApiService.isSubscriptionInactive(body), isTrue);
    });

    test('isSubscriptionInactive rejects other failures', () {
      expect(
          ApiService.isSubscriptionInactive(
              {'_statusCode': 402, 'data': {'code': 'other'}}),
          isFalse);
      expect(
          ApiService.isSubscriptionInactive(
              {'_statusCode': 402, 'data': 'nope'}),
          isFalse);
      expect(
          ApiService.isSubscriptionInactive(
              {'_statusCode': 401, 'data': {'code': 'subscription_inactive'}}),
          isFalse);
      expect(ApiService.isSubscriptionInactive({'_statusCode': 500}), isFalse);
      expect(ApiService.isSubscriptionInactive({'status': 'success'}), isFalse);
    });
  });

  group('applyInactivePayload', () {
    test('marks cached status inactive from 402 payload', () async {
      SharedPreferences.setMockInitialValues({});
      final svc = SubscriptionService.instance;
      await svc.clear();

      svc.applyInactivePayload({
        'code': 'subscription_inactive',
        'plan': 'trial',
        'subscription_status': 'expired',
        'is_trial': true,
        'days_remaining': 0,
      });

      final s = svc.status;
      expect(s, isNotNull);
      expect(s!.isActive, isFalse);
      expect(s.hasPremiumAccess, isFalse);
      expect(s.isTrial, isTrue);
      expect(s.plan, 'trial');
    });
  });
}
