import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/billing_service.dart';
import '../theme/lux_theme.dart';
import '../widgets/lux_background.dart';

class PaywallScreen extends StatefulWidget {
  const PaywallScreen({super.key});

  @override
  State<PaywallScreen> createState() => _PaywallScreenState();
}

enum PremiumPlan { monthly, threeMonths, lifetime }

class _PaywallScreenState extends State<PaywallScreen> {
  static const Color _blue = Color(0xFF39C2FF);

  static const String _privacyUrl =
      'https://sites.google.com/view/musclemind-app/privacy-policy';
  static const String _termsUrl =
      'https://sites.google.com/view/musclemind-app/terms-of-use';

  static const String _manageSubscriptionsUrl =
      'https://play.google.com/store/account/subscriptions';

  bool _loading = false;
  bool _initializing = true;
  PremiumPlan _selectedPlan = PremiumPlan.monthly;

  BillingService get _billing => BillingService();

  @override
  void initState() {
    super.initState();
    _billing.addListener(_billingChanged);
    _initBilling();
  }

  @override
  void dispose() {
    _billing.removeListener(_billingChanged);
    super.dispose();
  }

  void _billingChanged() {
    if (!mounted) return;
    setState(() {
      if (_billing.ownsLifetime) {
        _selectedPlan = PremiumPlan.lifetime;
      } else if (!_loading && !_billing.purchasePending &&
          !_canChoose(_selectedPlan)) {
        for (final plan in PremiumPlan.values) {
          if (_canChoose(plan)) {
            _selectedPlan = plan;
            break;
          }
        }
      }
    });
  }

  Future<void> _initBilling() async {
    try {
      await _billing.init();
      await _billing.refreshProducts();
      await _billing.refreshSubscriptionStatus();
    } catch (error) {
      debugPrint('Paywall init error: $error');
    } finally {
      if (mounted) {
        setState(() => _initializing = false);
        _billingChanged();
      }
    }
  }

  bool get _busy =>
      _loading || _initializing || _billing.purchasePending;

  String _basePlanIdForPlan(PremiumPlan plan) {
    return switch (plan) {
      PremiumPlan.monthly => BillingService.monthlyBasePlanId,
      PremiumPlan.threeMonths => BillingService.threeMonthsBasePlanId,
      PremiumPlan.lifetime => throw ArgumentError('Lifetime is not a subscription.'),
    };
  }

  String? _storePrice(PremiumPlan plan) {
    if (plan == PremiumPlan.lifetime) {
      return _billing.lifetimeProduct?.price;
    }
    return _billing.getPlanByBasePlanId(_basePlanIdForPlan(plan))?.price;
  }

  bool _canChoose(PremiumPlan plan) {
    if (_storePrice(plan) == null) return false;
    return plan == PremiumPlan.lifetime
        ? !_billing.ownsLifetime
        : !_billing.hasOwnedPremium;
  }

  String _priceForPlan(PremiumPlan plan) {
    if (plan == PremiumPlan.lifetime && _billing.ownsLifetime) return 'Owned';
    return _storePrice(plan) ?? (_initializing ? 'Loading…' : 'Unavailable');
  }

  String _periodForPlan(PremiumPlan plan) {
    return switch (plan) {
      PremiumPlan.monthly => '/ month',
      PremiumPlan.threeMonths => '/ 3 months',
      PremiumPlan.lifetime => 'one-time',
    };
  }

  String _subtitleForPlan(PremiumPlan plan) {
    return switch (plan) {
      PremiumPlan.monthly => 'Flexible access for focused study',
      PremiumPlan.threeMonths => 'Great for one exam cycle',
      PremiumPlan.lifetime => 'Pay once. No recurring lifetime payment.',
    };
  }

  String get _purchaseLabel {
    if (_billing.purchasePending) return 'Payment in progress';
    if (_billing.ownsLifetime) return 'Lifetime Premium owned';
    if (!_canChoose(_selectedPlan)) {
      return _billing.hasActiveSubscription ? 'Premium subscription active' : 'Plan unavailable';
    }
    return switch (_selectedPlan) {
      PremiumPlan.monthly => 'Subscribe monthly',
      PremiumPlan.threeMonths => 'Subscribe for 3 months',
      PremiumPlan.lifetime => 'Unlock Lifetime Access',
    };
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _handlePurchase() async {
    if (_busy || !_canChoose(_selectedPlan)) return;
    final plan = _selectedPlan;
    setState(() => _loading = true);
    try {
      await _billing.refreshSubscriptionStatus();
      if (!mounted) return;
      if (plan == PremiumPlan.lifetime) {
        bool allowExistingSubscription = false;
        if (_billing.ownsLifetime) {
          _showMessage('You already own Lifetime Premium.');
          return;
        }
        if (_billing.hasActiveSubscription) {
          allowExistingSubscription = await showDialog<bool>(
                context: context,
                builder: (dialogContext) => AlertDialog(
                  title: const Text('Already subscribed?'),
                  content: const Text(
                    'Lifetime access is a separate one-time purchase. '
                    'It does not cancel your current subscription or refund '
                    'previous payments. Your subscription will continue to '
                    'renew unless you cancel it in Google Play. '
                    'You can manage it from Settings.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dialogContext, false),
                      child: const Text('Go back'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(dialogContext, true),
                      child: const Text('Continue to purchase'),
                    ),
                  ],
                ),
              ) ??
              false;
          if (!allowExistingSubscription || !mounted) return;
        }
        await _billing.buyLifetime(
          allowExistingSubscription: allowExistingSubscription,
        );
      } else {
        await _billing.buySubscriptionByBasePlanId(_basePlanIdForPlan(plan));
      }
    } catch (error) {
      if (mounted) {
        _showMessage(error is StateError ? error.message.toString() :
            'Could not start the purchase. Please try again.');
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
        _billingChanged();
      }
    }
  }

  Future<void> _handleRestore() async {
    if (_loading || _initializing) return;
    setState(() => _loading = true);
    try {
      await _billing.restorePurchases();
      if (!mounted) return;
      _showMessage(_billing.ownsLifetime
          ? 'Lifetime Premium restored.'
          : _billing.hasActiveSubscription
              ? 'Premium subscription restored.'
              : _billing.purchasePending
                  ? 'Payment is pending in Google Play.'
                  : 'No active Premium purchase found.');
    } catch (_) {
      _showMessage('Could not verify purchases. Check Google Play and try again.');
    } finally {
      if (mounted) {
        setState(() => _loading = false);
        _billingChanged();
      }
    }
  }

  Future<void> _openExternalLink(String url) async {
    final Uri uri = Uri.parse(url);

    final bool ok = await launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
    );

    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open link.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: LuxTheme.black,
      body: LuxBackground(
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Row(
                children: [
                  IconButton(
                    onPressed:
                        _loading ? null : () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.arrow_back, color: Colors.white),
                  ),
                  const Expanded(
                    child: Text(
                      'MuscleMind Premium',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 48),
                ],
              ),
              const SizedBox(height: 12),

              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: LuxTheme.panel,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: _blue.withValues(alpha: 0.30)),
                  boxShadow: [
                    BoxShadow(
                      color: _blue.withValues(alpha: 0.08),
                      blurRadius: 20,
                      spreadRadius: 1,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: _blue.withValues(alpha: 0.22),
                            blurRadius: 30,
                            spreadRadius: 6,
                          ),
                        ],
                      ),
                      child: Image.asset(
                        'assets/logo/musclemind_icon.png',
                        width: 84,
                        height: 84,
                        fit: BoxFit.contain,
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'UNLOCK MUSCLEMIND PREMIUM',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: _blue,
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.3,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Get full access to all MCQ lessons, all OSCE stations, full exam mode, and advanced review tools.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.78),
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 20),
              _featureCard('All MCQ lessons'),
              _featureCard('All OSCE stations'),
              _featureCard('Full OSCE exam mode'),
              _featureCard('Advanced review and feedback'),

              const SizedBox(height: 20),
              if (_billing.hasOwnedPremium) ...[
                _featureCard(_billing.ownsLifetime
                    ? 'Lifetime Premium is active'
                    : 'Your Premium subscription is active'),
                if (_billing.hasActiveSubscription)
                  const Text(
                    'Your existing subscription remains active. Lifetime '
                    'access does not automatically cancel recurring payments.',
                    style: TextStyle(color: Colors.white70),
                  ),
                const SizedBox(height: 12),
              ],
              Text(
                'Choose your plan',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.96),
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),

              _planCard(
                plan: PremiumPlan.monthly,
                title: 'Monthly',
                price: _priceForPlan(PremiumPlan.monthly),
                period: _periodForPlan(PremiumPlan.monthly),
              ),
              _planCard(
                plan: PremiumPlan.threeMonths,
                title: '3 Months',
                price: _priceForPlan(PremiumPlan.threeMonths),
                period: _periodForPlan(PremiumPlan.threeMonths),
              ),
              _planCard(
                plan: PremiumPlan.lifetime,
                title: 'Lifetime Access',
                price: _priceForPlan(PremiumPlan.lifetime),
                period: _periodForPlan(PremiumPlan.lifetime),
              ),

              const SizedBox(height: 20),

              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: LuxTheme.panel,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: _blue.withValues(alpha: 0.25)),
                ),
                child: Column(
                  children: [
                    if (_initializing)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 12),
                        child: CircularProgressIndicator(),
                      ),

                    Text(
                      _billing.ownsLifetime
                          ? 'Lifetime Premium active'
                          : '${_priceForPlan(_selectedPlan)} ${_periodForPlan(_selectedPlan)}',
                      style: const TextStyle(
                        color: _blue,
                        fontSize: 28,
                        fontWeight: FontWeight.w900,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),

                    Text(
                      _subtitleForPlan(_selectedPlan),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.68),
                      ),
                    ),

                    const SizedBox(height: 16),

                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: (_busy || !_canChoose(_selectedPlan))
                            ? null
                            : _handlePurchase,
                        child: _loading
                            ? const SizedBox(
                                height: 20,
                                width: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Text(_purchaseLabel),
                      ),
                    ),

                    const SizedBox(height: 10),

                    TextButton(
                      onPressed:
                          (_loading || _initializing) ? null : _handleRestore,
                      child: const Text('Restore Purchase'),
                    ),

                    TextButton(
                      onPressed: _loading
                          ? null
                          : () => _openExternalLink(_manageSubscriptionsUrl),
                      child: const Text('Manage subscriptions'),
                    ),
                    if (_billing.lastPurchaseMessage != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _billing.lastPurchaseMessage!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white70),
                      ),
                    ],
                    if (!_initializing && !_billing.ownershipVerified)
                      const Text(
                        'Purchases could not be verified. Check Google Play '
                        'and use Restore Purchase to try again.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white70),
                      ),
                    if (!_initializing && !_billing.hasPlans)
                      const Text(
                        'No payment plans are available from Google Play yet.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white70),
                      ),
                  ],
                ),
              ),

              const SizedBox(height: 14),

              Text(
                'Monthly and 3-month subscriptions renew automatically unless cancelled. Lifetime access is a separate one-time payment.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.58),
                  fontSize: 12,
                  height: 1.45,
                ),
              ),

              const SizedBox(height: 10),

              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [
                  TextButton(
                    onPressed:
                        _loading ? null : () => _openExternalLink(_privacyUrl),
                    child: const Text('Privacy Policy'),
                  ),
                  Text(
                    '•',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.45),
                    ),
                  ),
                  TextButton(
                    onPressed:
                        _loading ? null : () => _openExternalLink(_termsUrl),
                    child: const Text('Terms of Use'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _featureCard(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: LuxTheme.panel,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: _blue.withValues(alpha: 0.22)),
        ),
        child: Row(
          children: [
            const Icon(Icons.check_circle, color: _blue),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                text,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _planCard({
    required PremiumPlan plan,
    required String title,
    required String price,
    required String period,
  }) {
    final bool enabled = _canChoose(plan);
    final bool selected = enabled && _selectedPlan == plan;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: _busy || !enabled ? null : () => setState(() => _selectedPlan = plan),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: selected ? _blue.withValues(alpha: 0.10) : LuxTheme.panel,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected ? _blue : _blue.withValues(alpha: 0.22),
              width: selected ? 1.6 : 1.0,
            ),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: _blue.withValues(alpha: 0.10),
                      blurRadius: 14,
                      spreadRadius: 1,
                    ),
                  ]
                : [],
          ),
          child: Row(
            children: [
              Icon(
                selected ? Icons.radio_button_checked : Icons.radio_button_off,
                color: enabled ? _blue : Colors.white38,
              ),
              const SizedBox(width: 12),

              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _subtitleForPlan(plan),
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.65),
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(width: 12),

              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    price,
                    style: const TextStyle(
                      color: _blue,
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  Text(
                    period,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.62),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
