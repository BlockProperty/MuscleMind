import 'package:flutter_test/flutter_test.dart';
import 'package:musclemind_app/core/premium_entitlements.dart';

void main() {
  const subscription = PremiumEntitlements(hasSubscription: true);
  const lifetime = PremiumEntitlements(hasLifetime: true);
  const both = PremiumEntitlements(hasSubscription: true, hasLifetime: true);
  const empty = PremiumEntitlements();

  group('Premium entitlements', () {
    test('all active subscription base plans use the original product', () {
      final owned = PremiumEntitlements.fromOwnedProducts([
        PremiumEntitlements.subscriptionProductId,
      ]);
      expect(owned.hasSubscription, isTrue);
      expect(owned.hasLifetime, isFalse);
      expect(owned.hasPremium, isTrue);
    });

    test('one-time purchase independently unlocks premium', () {
      final owned = PremiumEntitlements.fromOwnedProducts([
        PremiumEntitlements.lifetimeProductId,
      ]);
      expect(owned.hasSubscription, isFalse);
      expect(owned.hasLifetime, isTrue);
      expect(owned.hasPremium, isTrue);
    });

    test('unrecognized products never grant premium', () {
      final owned = PremiumEntitlements.fromOwnedProducts(['unrelated']);
      expect(owned.hasPremium, isFalse);
    });

    test('empty or failed purchase update preserves active subscription', () {
      final owned = subscription.reconcile(empty, completeSnapshot: false);
      expect(owned.hasSubscription, isTrue);
      expect(owned.hasPremium, isTrue);
    });

    test('lifetime completion preserves active subscription', () {
      final owned = subscription.reconcile(lifetime, completeSnapshot: false);
      expect(owned.hasLifetime, isTrue);
      expect(owned.hasSubscription, isTrue);
    });

    test('partial purchase query never revokes lifetime', () {
      final owned = both.reconcile(subscription, completeSnapshot: false);
      expect(owned.hasSubscription, isTrue);
      expect(owned.hasLifetime, isTrue);
    });

    test('expired subscription does not remove owned lifetime', () {
      final owned = both.reconcile(lifetime, completeSnapshot: true);
      expect(owned.hasSubscription, isFalse);
      expect(owned.hasLifetime, isTrue);
      expect(owned.hasPremium, isTrue);
    });

    test('refunded lifetime leaves an active subscription intact', () {
      final owned = both.reconcile(subscription, completeSnapshot: true);
      expect(owned.hasLifetime, isFalse);
      expect(owned.hasSubscription, isTrue);
      expect(owned.hasPremium, isTrue);
    });

    test('complete empty ownership snapshot relocks premium', () {
      final owned = both.reconcile(empty, completeSnapshot: true);
      expect(owned.hasPremium, isFalse);
    });
  });
}
