import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';

import 'premium_entitlements.dart';
import 'subscription_guard.dart';

class BillingPlan {
  final String productId;
  final String basePlanId;
  final String offerToken;
  final ProductDetails productDetails;
  final String price;
  final String title;
  final String description;

  const BillingPlan({
    required this.productId,
    required this.basePlanId,
    required this.offerToken,
    required this.productDetails,
    required this.price,
    required this.title,
    required this.description,
  });
}

class BillingService extends ChangeNotifier with WidgetsBindingObserver {
  BillingService._internal();

  static final BillingService _instance = BillingService._internal();
  factory BillingService() => _instance;

  final InAppPurchase _iap = InAppPurchase.instance;

  static const String subscriptionId = PremiumEntitlements.subscriptionProductId;
  static const String lifetimeId = PremiumEntitlements.lifetimeProductId;

  // Keep the original subscription product, including existing base plans.
  static const String monthlyBasePlanId = 'monthly-plan';
  static const String threeMonthsBasePlanId = '3months';
  static const String sixMonthsBasePlanId = '6months';
  static const String yearlyBasePlanId = 'yearly';

  StreamSubscription<List<PurchaseDetails>>? _purchaseSubscription;
  Future<void> _operations = Future<void>.value();
  Future<void>? _initialization;
  PremiumEntitlements _entitlements = const PremiumEntitlements();
  bool _launching = false;
  bool _awaitingPurchase = false;
  final Set<String> _pendingProductIds = {};

  List<ProductDetails> products = [];
  List<BillingPlan> plans = [];
  ProductDetails? lifetimeProduct;

  bool isAvailable = false;
  bool isInitialized = false;
  bool ownershipVerified = false;
  String? lastPurchaseMessage;

  bool get purchasePending =>
      _launching || _awaitingPurchase || _pendingProductIds.isNotEmpty;
  bool get hasActiveSubscription => _entitlements.hasSubscription;
  bool get ownsLifetime => _entitlements.hasLifetime;
  bool get hasOwnedPremium => _entitlements.hasPremium;
  bool get hasPlans => plans.isNotEmpty || lifetimeProduct != null;

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Serialize snapshots and purchase updates so neither can overwrite a
  /// newer entitlement with a partial result.
  Future<void> _enqueue(Future<void> Function() operation) {
    final next = _operations.then((_) => operation());
    _operations = next.catchError((Object error, StackTrace stack) {
      debugPrint('Billing operation failed: $error');
    });
    return next;
  }

  Future<void> init() => _initialization ??= _initialize();

  Future<void> _initialize() async {
    // Do not trust an old aggregate Hive flag across app launches/accounts.
    // Debug access is controlled independently by SubscriptionGuard.
    await SubscriptionGuard.deactivatePremium();
    if (!_isAndroid) {
      isInitialized = true;
      notifyListeners();
      return;
    }

    WidgetsBinding.instance.addObserver(this);
    _listenToPurchases();
    try {
      await loadProducts();
      await refreshSubscriptionStatus();
    } catch (error) {
      // A failed lookup is not proof that a purchase has expired or been
      // refunded. Preserve any entitlement confirmed in this session.
      debugPrint('Billing initialization: $error');
    } finally {
      isInitialized = true;
      notifyListeners();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && isInitialized && _isAndroid) {
      unawaited(refreshSubscriptionStatus().catchError((Object error) {
        debugPrint('Play ownership refresh on resume failed: $error');
      }));
    }
  }

  Future<void> loadProducts() async {
    try {
      isAvailable = _isAndroid && await _iap.isAvailable();
      if (!isAvailable) {
        products = [];
        plans = [];
        lifetimeProduct = null;
        return;
      }

      final response = await _iap.queryProductDetails({
        subscriptionId,
        lifetimeId,
      });
      products = response.productDetails;
      plans = _extractPlans(products);
      lifetimeProduct = null;
      for (final product in products) {
        if (product.id == lifetimeId &&
            product is GooglePlayProductDetails &&
            product.subscriptionIndex == null &&
            product.productDetails.oneTimePurchaseOfferDetails != null &&
            product.price.trim().isNotEmpty) {
          lifetimeProduct = product;
          break;
        }
      }

      if (response.error != null) {
        debugPrint('Product query error: ${response.error}');
      }
      if (response.notFoundIDs.isNotEmpty) {
        debugPrint('Products not available: ${response.notFoundIDs}');
      }
    } catch (error) {
      products = [];
      plans = [];
      lifetimeProduct = null;
      debugPrint('Product query failed: $error');
    } finally {
      notifyListeners();
    }
  }

  List<BillingPlan> _extractPlans(List<ProductDetails> list) {
    final extracted = <BillingPlan>[];
    for (final product in list) {
      if (product.id != subscriptionId || product is! GooglePlayProductDetails) {
        continue;
      }
      final index = product.subscriptionIndex;
      final offers = product.productDetails.subscriptionOfferDetails;
      if (index == null || offers == null || index >= offers.length) continue;
      final offer = offers[index];

      // Every GooglePlayProductDetails instance corresponds to one offer.
      // Use the regular base plan, not an introductory or promotional offer,
      // so the displayed recurring price matches the plan being purchased.
      if (offer.offerId != null ||
          offer.offerIdToken.isEmpty ||
          offer.pricingPhases.length != 1 ||
          product.price.trim().isEmpty) {
        continue;
      }
      extracted.add(
        BillingPlan(
          productId: product.id,
          basePlanId: offer.basePlanId,
          offerToken: offer.offerIdToken,
          productDetails: product,
          price: product.price,
          title: product.title,
          description: product.description,
        ),
      );
    }
    return extracted;
  }

  BillingPlan? getPlanByBasePlanId(String basePlanId) {
    for (final plan in plans) {
      if (plan.basePlanId == basePlanId) return plan;
    }
    // Compatibility with the earlier app's monthly ID, if Play returns it.
    if (basePlanId == monthlyBasePlanId) {
      for (final plan in plans) {
        if (plan.basePlanId == 'monthly') return plan;
      }
    }
    return null;
  }

  void _listenToPurchases() {
    _purchaseSubscription ??= _iap.purchaseStream.listen(
      (purchases) {
        unawaited(_enqueue(() => _handlePurchaseUpdates(purchases))
            .catchError((Object error) {
          lastPurchaseMessage = 'Could not confirm the purchase. Try Restore Purchase.';
          notifyListeners();
        }));
      },
      onError: (Object error) {
        _awaitingPurchase = false;
        lastPurchaseMessage = 'Purchase update unavailable. Try Restore Purchase.';
        debugPrint('Purchase stream error: $error');
        notifyListeners();
      },
    );
  }

  /// Client-side Play state validation. Server verification is not provided
  /// by this app; do not treat a local Hive flag as proof of purchase.
  bool _isOwnedPurchase(PurchaseDetails purchase) {
    return PremiumEntitlements.supportsProduct(purchase.productID) &&
        purchase is GooglePlayPurchaseDetails &&
        (purchase.status == PurchaseStatus.purchased ||
            purchase.status == PurchaseStatus.restored) &&
        purchase.billingClientPurchase.purchaseState.name == 'purchased' &&
        purchase.verificationData.serverVerificationData.trim().isNotEmpty;
  }

  Future<void> _applyOwnedPurchases(
    List<PurchaseDetails> purchases, {
    required bool completeSnapshot,
  }) async {
    final valid = purchases.where(_isOwnedPurchase).toList();
    final observed = PremiumEntitlements.fromOwnedProducts(
      valid.map((purchase) => purchase.productID),
    );
    final next = _entitlements.reconcile(
      observed,
      completeSnapshot: completeSnapshot,
    );

    // Persist the aggregate for the app's existing feature gates.
    // The authoritative verification is repeated on launch and resume.
    if (next.hasPremium != SubscriptionGuard.storedPremium) {
      if (next.hasPremium) {
        await SubscriptionGuard.activatePremium();
      } else {
        await SubscriptionGuard.deactivatePremium();
      }
    }
    _entitlements = next;

    // Only acknowledge a confirmed, completed, recognized purchase, after
    // granting its entitlement. In particular, never consume lifetime access.
    for (final purchase in valid) {
      if (purchase.pendingCompletePurchase) {
        try {
          await _iap.completePurchase(purchase);
        } catch (error) {
          // A later ownership query will retry acknowledgement.
          debugPrint('Purchase acknowledgement failed: $error');
        }
      }
    }
  }

  Future<void> _handlePurchaseUpdates(List<PurchaseDetails> purchases) async {
    final relevant = purchases.where((purchase) =>
        PremiumEntitlements.supportsProduct(purchase.productID) ||
        purchase.productID.isEmpty).toList();
    if (relevant.isEmpty) return;

    // Streams are deltas, not all owned products. Failure, cancellation and
    // pending events must never revoke another completed purchase.
    await _applyOwnedPurchases(relevant, completeSnapshot: false);
    if (relevant.any(_isOwnedPurchase)) {
      lastPurchaseMessage = ownsLifetime
          ? 'Lifetime Premium is unlocked.'
          : 'Premium subscription is active.';
    } else if (relevant.any((p) => p.status == PurchaseStatus.pending)) {
      lastPurchaseMessage = 'Payment is pending. Access will unlock after payment completes.';
    } else if (relevant.any((p) => p.status == PurchaseStatus.canceled)) {
      lastPurchaseMessage = 'Purchase cancelled. Your existing access is unchanged.';
    } else if (relevant.any((p) => p.status == PurchaseStatus.error)) {
      lastPurchaseMessage = 'Purchase could not be completed. Check Google Play or try Restore Purchase.';
    }
    // A status update for one product must not clear another pending payment.
    for (final purchase in relevant) {
      if (!PremiumEntitlements.supportsProduct(purchase.productID)) continue;
      if (purchase.status == PurchaseStatus.pending) {
        _pendingProductIds.add(purchase.productID);
      } else if (_isOwnedPurchase(purchase) ||
          purchase.status == PurchaseStatus.canceled ||
          purchase.status == PurchaseStatus.error) {
        _pendingProductIds.remove(purchase.productID);
      }
    }
    _awaitingPurchase = false;
    notifyListeners();
  }

  Future<void> _refreshOwnership() async {
    try {
      isAvailable = _isAndroid && await _iap.isAvailable();
      if (!isAvailable) {
        throw StateError('Google Play billing is unavailable.');
      }
      final addition =
          _iap.getPlatformAddition<InAppPurchaseAndroidPlatformAddition>();
      final response = await addition.queryPastPurchases();
      final complete = response.error == null;
      // This API queries subscriptions AND one-time purchases. A complete
      // empty result is meaningful; an error/partial response is not.
      await _applyOwnedPurchases(response.pastPurchases,
          completeSnapshot: complete);
      if (!complete) {
        throw StateError('Google Play could not verify all purchases.');
      }
      ownershipVerified = true;
      _pendingProductIds
        ..clear()
        ..addAll(response.pastPurchases
            .where((purchase) =>
                PremiumEntitlements.supportsProduct(purchase.productID) &&
                purchase.status == PurchaseStatus.pending)
            .map((purchase) => purchase.productID));
      _awaitingPurchase = false;
    } catch (_) {
      ownershipVerified = false;
      rethrow;
    } finally {
      notifyListeners();
    }
  }

  Future<void> refreshSubscriptionStatus() => _enqueue(_refreshOwnership);
  Future<void> restorePurchases() => refreshSubscriptionStatus();
  Future<void> refreshProducts() => loadProducts();

  Future<void> buySubscriptionByBasePlanId(String basePlanId) async {
    if (basePlanId != monthlyBasePlanId && basePlanId != threeMonthsBasePlanId) {
      throw StateError('This subscription is no longer offered to new customers.');
    }
    await _startPurchase(() {
      if (hasOwnedPremium) {
        throw StateError('You already have Premium access. Manage existing subscriptions in Google Play.');
      }
      final plan = getPlanByBasePlanId(basePlanId);
      if (plan == null) throw StateError('This plan is unavailable in Google Play.');
      return GooglePlayPurchaseParam(
        productDetails: plan.productDetails,
        offerToken: plan.offerToken,
      );
    });
  }

  Future<void> buyLifetime({required bool allowExistingSubscription}) async {
    await _startPurchase(() {
      if (ownsLifetime) throw StateError('You already own Lifetime Premium.');
      if (hasActiveSubscription && !allowExistingSubscription) {
        throw StateError('An active subscription was found. Review overlapping payments before purchasing lifetime access.');
      }
      final product = lifetimeProduct;
      if (product == null) {
        throw StateError('Lifetime Premium is not currently available in Google Play.');
      }
      // The backwards-compatible one-time purchase option uses no
      // subscription offer token. This purchase is never consumed.
      return PurchaseParam(productDetails: product);
    });
  }

  Future<void> _startPurchase(PurchaseParam Function() createParam) async {
    if (purchasePending) {
      throw StateError('A payment is already in progress. Try Restore Purchase.');
    }
    _launching = true;
    lastPurchaseMessage = null;
    notifyListeners();
    try {
      // Recheck ownership immediately before opening the Play checkout so
      // an existing subscription or lifetime purchase cannot be overlooked.
      await refreshSubscriptionStatus();
      if (_pendingProductIds.isNotEmpty) {
        throw StateError('A payment is pending in Google Play.');
      }
      final param = createParam();
      _awaitingPurchase = true;
      final launched = await _iap.buyNonConsumable(purchaseParam: param);
      if (!launched) {
        _awaitingPurchase = false;
        throw StateError('Google Play could not open the purchase.');
      }
    } catch (_) {
      _awaitingPurchase = false;
      rethrow;
    } finally {
      _launching = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_purchaseSubscription?.cancel());
    super.dispose();
  }
}
