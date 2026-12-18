/// Separates subscription access from a non-consumable Play purchase.
///
/// Only a successful, complete Play ownership query may remove an entitlement.
/// An individual purchase update (or a partial query) is additive.
class PremiumEntitlements {
  static const subscriptionProductId = 'musclemind_premium_monthly';
  static const lifetimeProductId = 'musclemind_premium_lifetime';

  final bool hasSubscription;
  final bool hasLifetime;

  const PremiumEntitlements({
    this.hasSubscription = false,
    this.hasLifetime = false,
  });

  bool get hasPremium => hasSubscription || hasLifetime;

  static bool supportsProduct(String productId) =>
      productId == subscriptionProductId || productId == lifetimeProductId;

  factory PremiumEntitlements.fromOwnedProducts(Iterable<String> productIds) {
    final ids = productIds.toSet();
    return PremiumEntitlements(
      hasSubscription: ids.contains(subscriptionProductId),
      hasLifetime: ids.contains(lifetimeProductId),
    );
  }

  PremiumEntitlements reconcile(
    PremiumEntitlements observed, {
    required bool completeSnapshot,
  }) {
    if (completeSnapshot) return observed;
    return PremiumEntitlements(
      hasSubscription: hasSubscription || observed.hasSubscription,
      hasLifetime: hasLifetime || observed.hasLifetime,
    );
  }
}
