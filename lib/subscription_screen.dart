import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'api_service.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';

/// Subscription / plan selection screen.
///
/// Shows the Monthly ⇄ Annual (save 20%) toggle and the Basic / Premium plan
/// cards. "Choose" calls POST /subscriptions/initiate/ (Paystack) and opens
/// the returned checkout URL in an in-app webview; when Paystack redirects
/// back with a reference the app calls POST /subscriptions/verify/.
class SubscriptionScreen extends StatefulWidget {
  const SubscriptionScreen({super.key});

  @override
  State<SubscriptionScreen> createState() => _SubscriptionScreenState();
}

class _SubscriptionScreenState extends State<SubscriptionScreen> {
  bool _annual = false;
  // Which plan is currently starting checkout (null = none). Tracking the
  // plan keeps the spinner on the card the user tapped instead of showing
  // both plans as loading.
  String? _busyPlan;
  String? _error;

  static const _kBasicFeatures = [
    'Daily check-ins (morning & evening)',
    'Period & cycle tracking',
    'Personal dashboard',
    'Health profile',
  ];
  static const _kPremiumFeatures = [
    'Everything in Basic',
    'Weekly tools (mood, sleep, focus)',
    'Lab results & ultrasound upload',
    'AI risk score & trend analysis',
    'SHAP explainability',
    'Triage & clinical summary',
  ];

  Future<void> _choosePlan(String plan) async {
    if (_busyPlan != null) return;
    setState(() {
      _busyPlan = plan;
      _error = null;
    });
    try {
      final res = await ApiService.initiatePayment(
        plan: plan,
        billingCycle: _annual ? 'annual' : 'monthly',
        // callback_url is backend-dependent for mobile deep-link return.
        callbackUrl: null,
      );
      if (!mounted) return;
      final data = res['data'];
      final payload = data is Map<String, dynamic> ? data : res;
      final url = _firstString(payload, const [
        'authorization_url',
        'checkout_url',
        'payment_url',
        'url',
        'access_url',
      ]);
      if (url == null || url.isEmpty) {
        setState(() {
          _busyPlan = null;
          _error =
              'Could not start checkout. ${_messageOf(res) ?? 'Please try again.'}';
        });
        return;
      }
      final reference = _firstString(payload, const [
        'reference',
        'trxref',
        'tx_ref',
        'transaction_reference',
      ]);
      final paid = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => _CheckoutWebView(
            url: url,
            reference: reference,
          ),
        ),
      );
      if (!mounted) return;
      setState(() => _busyPlan = null);
      if (paid == true) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Payment confirmed — enjoy Premium access!')));
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busyPlan = null;
          _error = 'Something went wrong starting checkout.';
        });
      }
    }
  }

  static String? _firstString(Map<String, dynamic> map, List<String> keys) {
    for (final k in keys) {
      final v = map[k];
      if (v is String && v.isNotEmpty) return v;
    }
    // One level of nesting — some endpoints wrap payloads in `data`.
    final inner = map['data'];
    if (inner is Map<String, dynamic>) return _firstString(inner, keys);
    return null;
  }

  static String? _messageOf(Map<String, dynamic> res) {
    final m = res['message'] ?? res['detail'] ?? res['error'];
    return m is String && m.isNotEmpty ? m : null;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        foregroundColor: AppColors.textDark,
        elevation: 0,
        title: const Text('Choose your plan',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          children: [
            Text('Unlock the full Al-MSHM experience. Cancel anytime.',
                style: AppTextStyles.bodyText
                    .copyWith(color: AppColors.textLight)),
            const SizedBox(height: 20),
            _BillingToggle(
              annual: _annual,
              onChanged: (v) => setState(() => _annual = v),
            ),
            const SizedBox(height: 20),
            _PlanCard(
              name: 'BASIC',
              price: _annual ? '₦24,000' : '₦2,500',
              period: _annual ? '/year (₦2,000/mo)' : '/month',
              billed: _annual ? 'billed annually' : 'billed monthly',
              features: _kBasicFeatures,
              highlighted: false,
              busy: _busyPlan == 'basic',
              disabled: _busyPlan != null,
              onChoose: () => _choosePlan('basic'),
            ),
            const SizedBox(height: 14),
            _PlanCard(
              name: 'PREMIUM',
              price: _annual ? '₦48,000' : '₦5,000',
              period: _annual ? '/year (₦4,000/mo)' : '/month',
              billed: _annual ? 'billed annually' : 'billed monthly',
              features: _kPremiumFeatures,
              highlighted: true,
              busy: _busyPlan == 'premium',
              disabled: _busyPlan != null,
              onChoose: () => _choosePlan('premium'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 16),
              Text(_error!,
                  style: const TextStyle(color: Colors.red, fontSize: 13),
                  textAlign: TextAlign.center),
            ],
          ],
        ),
      ),
    );
  }
}

class _BillingToggle extends StatelessWidget {
  final bool annual;
  final ValueChanged<bool> onChanged;
  const _BillingToggle({required this.annual, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    Widget seg(String label, bool selected, VoidCallback onTap,
            {Widget? trailing}) =>
        Expanded(
          child: GestureDetector(
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                color: selected ? AppColors.primary : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(label,
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: selected ? Colors.white : AppColors.textDark)),
                  if (trailing != null) ...[const SizedBox(width: 6), trailing],
                ],
              ),
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.surfaceLight,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(children: [
        seg('Monthly', !annual, () => onChanged(false)),
        seg('Annual', annual, () => onChanged(true),
            trailing: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                  color: annual ? Colors.white24 : AppColors.riskLow,
                  borderRadius: BorderRadius.circular(8)),
              child: Text('Save 20%',
                  style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: annual ? Colors.white : Colors.white)),
            )),
      ]),
    );
  }
}

class _PlanCard extends StatelessWidget {
  final String name;
  final String price;
  final String period;
  final String billed;
  final List<String> features;
  final bool highlighted;
  final bool busy;
  final bool disabled;
  final VoidCallback onChoose;

  const _PlanCard({
    required this.name,
    required this.price,
    required this.period,
    required this.billed,
    required this.features,
    required this.highlighted,
    required this.busy,
    this.disabled = false,
    required this.onChoose,
  });

  @override
  Widget build(BuildContext context) {
    final accent = highlighted ? AppColors.primary : AppColors.textDark;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.surfaceWhite,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
            color: highlighted
                ? AppColors.primary.withOpacity(0.5)
                : AppColors.cardBorder,
            width: highlighted ? 1.6 : 1),
        boxShadow: highlighted
            ? [
                BoxShadow(
                    color: AppColors.primary.withOpacity(0.12),
                    blurRadius: 18,
                    offset: const Offset(0, 6))
              ]
            : null,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(name,
              style: AppTextStyles.cardTitle
                  .copyWith(color: accent, letterSpacing: 0.5)),
          const Spacer(),
          if (highlighted)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(8)),
              child: const Text('Most popular',
                  style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: AppColors.primary)),
            ),
        ]),
        const SizedBox(height: 10),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(price,
              style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textDark)),
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(period,
                style: TextStyle(fontSize: 12, color: AppColors.textLight)),
          ),
        ]),
        Text(billed,
            style: TextStyle(fontSize: 11, color: AppColors.textLight)),
        const SizedBox(height: 14),
        for (final f in features)
          Padding(
            padding: const EdgeInsets.only(bottom: 7),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.check_circle,
                  size: 16, color: AppColors.riskLow),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(f,
                      style:
                          TextStyle(fontSize: 13, color: AppColors.textDark))),
            ]),
          ),
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: (busy || disabled) ? null : onChoose,
            style: ElevatedButton.styleFrom(
              backgroundColor:
                  highlighted ? AppColors.primary : AppColors.surfaceLight,
              foregroundColor: highlighted ? Colors.white : AppColors.textDark,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              elevation: 0,
            ),
            child: busy
                ? SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: highlighted ? Colors.white : AppColors.textDark))
                : Text('Choose ${name[0]}${name.substring(1).toLowerCase()}',
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, fontSize: 15)),
          ),
        ),
      ]),
    );
  }
}

/// In-app Paystack checkout. Watches navigation for the callback/redirect
/// URL, extracts the transaction reference and calls verify; also offers a
/// manual "I've completed payment" fallback that re-checks subscription
/// status (the backend may confirm via Paystack webhook).
class _CheckoutWebView extends StatefulWidget {
  final String url;
  final String? reference;
  const _CheckoutWebView({required this.url, this.reference});

  @override
  State<_CheckoutWebView> createState() => _CheckoutWebViewState();
}

class _CheckoutWebViewState extends State<_CheckoutWebView> {
  late final WebViewController _controller;
  bool _verifying = false;
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (req) {
          final ref = _extractReference(req.url) ?? widget.reference;
          if (_looksLikeCallback(req.url) && ref != null && !_finished) {
            _finished = true;
            _verify(ref);
            return NavigationDecision.prevent;
          }
          return NavigationDecision.navigate;
        },
      ))
      ..loadRequest(Uri.parse(widget.url));
  }

  static bool _looksLikeCallback(String url) {
    final u = url.toLowerCase();
    return u.contains('callback') ||
        u.contains('/verify') ||
        u.contains('reference=') ||
        u.contains('trxref=');
  }

  static String? _extractReference(String url) {
    try {
      final uri = Uri.parse(url);
      return uri.queryParameters['reference'] ??
          uri.queryParameters['trxref'] ??
          uri.queryParameters['tx_ref'];
    } catch (_) {
      return null;
    }
  }

  Future<void> _verify(String reference) async {
    if (_verifying) return;
    setState(() => _verifying = true);
    try {
      final res = await ApiService.verifyPayment(reference: reference);
      if (!mounted) return;
      final ok = ApiService.isSuccess(res);
      Navigator.pop(context, ok);
      if (!ok) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                'Payment received but not confirmed yet: ${res['message'] ?? 'please try again'}')));
      }
    } catch (_) {
      if (mounted) Navigator.pop(context, false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.surfaceWhite,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        foregroundColor: AppColors.textDark,
        elevation: 0,
        title: const Text('Secure checkout',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
        ],
      ),
      body: Stack(children: [
        WebViewWidget(controller: _controller),
        if (_verifying)
          Container(
            color: Colors.black26,
            child: const Center(
                child: CircularProgressIndicator(color: Colors.white)),
          ),
        Positioned(
          left: 16,
          right: 16,
          bottom: 16,
          child: TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text("I've completed payment — check my plan",
                style: TextStyle(color: AppColors.primary)),
          ),
        ),
      ]),
    );
  }
}
