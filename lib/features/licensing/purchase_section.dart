import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../data/licensing/license_gateway.dart';
import '../../core/payment_page_navigation.dart';
import '../../core/checkout_return_bridge.dart';
import '../../domain/services/license_purchase_service.dart';

String _shillings(int amount) => 'KSh ${NumberFormat.decimalPattern().format(amount)}';

/// The plans on the activation screen: tap one, pay on Paystack's page (card or
/// M-Pesa), and this device is activated by itself when the payment is
/// confirmed - no key to type. Prices and lengths come from the license server;
/// nothing here decides them. A payment left half-done (the app was closed on
/// the payment page) is offered back as a "Payment in progress" card.
///
/// Never gets in the way of the license-key field below it: with no internet, or
/// before the vendor's payment account is set up, this just says so and the key
/// still works.
class PurchaseSection extends ConsumerStatefulWidget {
  const PurchaseSection({super.key, required this.onActivated});

  /// Called once a purchase has activated this device - the activation screen
  /// uses it to run the same follow-up as after typing a key.
  final VoidCallback onActivated;

  @override
  ConsumerState<PurchaseSection> createState() => _PurchaseSectionState();
}

class _PurchaseSectionState extends ConsumerState<PurchaseSection>
    with WidgetsBindingObserver {
  /// The longest starting a payment may take (one server call plus this device
  /// identifying itself) before the person is told and can try again.
  static const _startTimeout = Duration(seconds: 60);

  PlanCatalog? _catalog;
  bool _loadingPlans = true;
  String? _plansError;
  PendingPurchase? _pending;
  String? _startingPlanId;
  String? _error;
  Timer? _plansRefresh;
  bool _fetchingPlans = false;
  bool _autoResumingPending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    CheckoutReturnBridge.signal.addListener(_paymentReturned);
    // Keep an open activation screen in sync with edits made in generator.html.
    // A newly opened screen still fetches at once in _loadPlans below.
    _plansRefresh = Timer.periodic(const Duration(seconds: 20), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _loadPlans(quiet: true);
      }
    });
    _loadPending(autoResume: true);
    _loadPlans();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _loadPlans(quiet: true);
  }

  @override
  void dispose() {
    _plansRefresh?.cancel();
    CheckoutReturnBridge.signal.removeListener(_paymentReturned);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _paymentReturned() {
    final pending = _pending;
    if (pending != null && mounted && !_autoResumingPending) {
      _autoResumingPending = true;
      unawaited(_wait(pending, openPage: false).whenComplete(() {
        _autoResumingPending = false;
      }));
    }
  }

  Future<void> _loadPending({bool autoResume = false}) async {
    PendingPurchase? pending;
    try {
      pending = await ref.read(licensePurchaseServiceProvider).pending();
    } catch (_) {}
    if (!mounted) return;
    setState(() => _pending = pending);
    // A browser purchase leaves this tab for Paystack and is returned here by
    // the fixed server callback. Resume the remembered purchase automatically
    // instead of requiring a manual "Check payment" action.
    if (autoResume && pending != null && !_autoResumingPending) {
      _autoResumingPending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await _wait(pending!, openPage: false);
        _autoResumingPending = false;
      });
    }
  }

  Future<void> _loadPlans({bool quiet = false}) async {
    if (_fetchingPlans) return;
    _fetchingPlans = true;
    if (!quiet || _catalog == null) {
      setState(() {
        _loadingPlans = true;
        _plansError = null;
      });
    }
    try {
      final catalog = await ref.read(licensePurchaseServiceProvider).loadPlans();
      if (!mounted) return;
      setState(() {
        _catalog = catalog;
        _loadingPlans = false;
        _plansError = null;
      });
    } on LicenseOfflineException {
      if (!mounted) return;
      if (!quiet || _catalog == null) {
        setState(() {
          _loadingPlans = false;
          _plansError = "Couldn't load the plans - check your internet connection.";
        });
      }
    } catch (_) {
      if (!mounted) return;
      if (!quiet || _catalog == null) {
        setState(() {
          _loadingPlans = false;
          _plansError = "Couldn't load the plans right now.";
        });
      }
    } finally {
      _fetchingPlans = false;
    }
  }

  Future<void> _buy(PurchasePlan plan) async {
    final service = ref.read(licensePurchaseServiceProvider);
    // A price edited in generator.html must be shown before the customer
    // enters an email or opens Paystack, even during the refresh interval.
    setState(() {
      _startingPlanId = plan.id;
      _error = null;
    });
    try {
      final current = await service.loadPlans();
      if (!mounted) return;
      PurchasePlan? selected;
      for (final candidate in current.plans) {
        if (candidate.id == plan.id) { selected = candidate; break; }
      }
      final changed = selected == null ||
          selected.amountKes != plan.amountKes ||
          selected.label != plan.label ||
          selected.months != plan.months ||
          selected.days != plan.days ||
          selected.lifetime != plan.lifetime;
      setState(() {
        _catalog = current;
        _startingPlanId = null;
        if (changed) _error = 'The plans changed. Review the current price and choose again.';
      });
      if (changed) return;
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _startingPlanId = null;
        _error = 'Could not confirm the current price. Check your connection and try again.';
      });
      return;
    }
    final email = await showDialog<String>(
      context: context,
      builder: (_) => _EmailDialog(
        plan: plan,
        initialEmail: null,
        lastEmail: service.lastEmail(),
      ),
    );
    if (email == null || !mounted) return;

    setState(() {
      _startingPlanId = plan.id;
      _error = null;
    });
    try {
      // Bounded as a whole as well: whatever stalls, the spinner ends in words.
      final purchase = await service
          .start(plan, email)
          .timeout(_startTimeout);
      if (!mounted) return;
      setState(() {
        _startingPlanId = null;
        _pending = purchase;
      });
      if (kIsWeb) {
        // Same-tab navigation is not subject to popup blocking. Paystack's
        // callback returns this tab to /app/, where the remembered purchase is
        // picked up and checked automatically.
        await replaceWithPaymentPage(Uri.parse(purchase.paymentUrl));
        return;
      }
      await _wait(purchase, openPage: true);
    } on LicenseOfflineException {
      if (!mounted) return;
      setState(() {
        _startingPlanId = null;
        _error = 'Could not reach the server. Check your internet connection and try again.';
      });
    } on LicenseException catch (e) {
      if (!mounted) return;
      setState(() {
        _startingPlanId = null;
        _error = e.message;
      });
    } on TimeoutException {
      if (!mounted) return;
      setState(() {
        _startingPlanId = null;
        _error =
            'This is taking too long. Check your internet connection and try '
            'again - nothing has been charged.';
      });
    } catch (error) {
      // Anything unexpected must still end the spinner, and say what it was.
      if (!mounted) return;
      setState(() {
        _startingPlanId = null;
        _error =
            'Could not start the payment (${'$error'.replaceAll(RegExp(r'\s+'), ' ').trim()}). '
            'Try again - nothing has been charged.';
      });
    }
  }

  Future<void> _wait(PendingPurchase purchase, {required bool openPage}) async {
    final outcome = await showDialog<PurchaseCheckKind>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PaymentDialog(purchase: purchase, openPageAtStart: openPage),
    );
    if (!mounted) return;
    if (outcome == PurchaseCheckKind.activated) {
      widget.onActivated();
      return;
    }
    await _loadPending();
  }

  Future<void> _forget(PendingPurchase purchase) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Forget this payment?'),
        content: Text(
          'If you have already paid, do not forget it - open the payment status '
          'instead. If you need help, contact NexaPOS with this reference:\n\n'
          '${purchase.reference}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep it'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Forget it'),
          ),
        ],
      ),
    );
    if (sure != true) return;
    await ref.read(licensePurchaseServiceProvider).cancel();
    await _loadPending();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final catalog = _catalog;
    final pending = _pending;
    final busy = _startingPlanId != null;
    final canPay = catalog?.purchasingEnabled == true && pending == null && !busy;

    final children = <Widget>[];

    if (pending != null) {
      children.add(
        Card(
          key: const Key('purchase-in-progress'),
          color: theme.colorScheme.primaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Payment in progress', style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(
                  '${_shillings(pending.amountKes)} for ${pending.planLabel}. '
                  'If you have paid, tap Check payment and this device activates '
                  'by itself.',
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    FilledButton(
                      key: const Key('check-payment'),
                      onPressed: () => _wait(pending, openPage: false),
                      child: const Text('View payment status'),
                    ),
                    TextButton(
                      key: const Key('forget-payment'),
                      onPressed: () => _forget(pending),
                      child: const Text('Forget it'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      children.add(const SizedBox(height: 12));
    }

    children.add(
      Text(
        'Choose a plan',
        style: theme.textTheme.titleMedium,
        textAlign: TextAlign.center,
      ),
    );
    children.add(const SizedBox(height: 4));
    children.add(
      Text(
        'Pay securely with card or M-Pesa. This device activates '
        'by itself, no key to type.',
        style: theme.textTheme.bodySmall,
        textAlign: TextAlign.center,
      ),
    );
    children.add(const SizedBox(height: 12));

    if (_loadingPlans) {
      children.add(
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 16),
          child: Center(
            child: SizedBox(
              height: 20,
              width: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
      );
    } else if (catalog == null || catalog.plans.isEmpty) {
      children.add(
        Column(
          children: [
            Text(
              _plansError ?? "Plans aren't available right now.",
              key: const Key('plans-error'),
              textAlign: TextAlign.center,
            ),
            TextButton(
              key: const Key('retry-plans'),
              onPressed: _loadPlans,
              child: const Text('Try again'),
            ),
          ],
        ),
      );
    } else {
      // "Best value" is judged among the ordinary plans only: a token-price test plan
      // (KSh 5 for a day) would otherwise always win the comparison. A lifetime plan
      // cannot be compared per month, and pay-once is the deal that lasts longest, so
      // when there is exactly one - and something else to choose instead - it is the
      // one marked; otherwise it is the cheapest month by month.
      final lifetimePlans = catalog.plans
          .where((p) => p.lifetime && !p.isTest)
          .toList();
      final ordinary = catalog.plans.where((p) => !p.isTest).toList();
      final lifetimeIsBest = lifetimePlans.length == 1 && ordinary.length > 1;
      final comparable = catalog.plans
          .where((p) => !p.isTest && !p.lifetime && p.months > 0)
          .toList();
      final cheapestPerMonth = comparable.isEmpty
          ? null
          : comparable
                .map((p) => p.amountKes / p.months)
                .reduce((a, b) => a < b ? a : b);
      final cheapest = cheapestPerMonth == null
          ? const <PurchasePlan>[]
          : comparable
                .where((p) => p.amountKes / p.months == cheapestPerMonth)
                .toList();
      for (final plan in catalog.plans) {
        children.add(
          _PlanCard(
            plan: plan,
            bestValue: lifetimeIsBest
                ? plan.id == lifetimePlans.single.id
                : comparable.length > 1 &&
                      cheapest.length == 1 &&
                      cheapest.single.id == plan.id,
            starting: _startingPlanId == plan.id,
            enabled: canPay,
            onTap: () => _buy(plan),
          ),
        );
        children.add(const SizedBox(height: 8));
      }
      if (!catalog.purchasingEnabled) {
        children.add(
          Text(
            "Online payment isn't available yet. Use a license key below, or "
            'chat with us on WhatsApp.',
            key: const Key('payments-unavailable'),
            style: theme.textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
        );
      }
    }

    if (_error != null) {
      children.add(const SizedBox(height: 8));
      children.add(
        Text(
          _error!,
          key: const Key('purchase-error'),
          style: TextStyle(color: theme.colorScheme.error),
          textAlign: TextAlign.center,
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

/// The small line under a plan's name: the monthly cost for an ordinary plan, and
/// how long it lasts for a test or other short one.
String _subtitle(PurchasePlan plan) {
  if (plan.lifetime && !plan.isTest) return 'Pay once - never expires';
  if (plan.isTest) return 'To try paying - valid for ${_length(plan)}';
  if (plan.months > 0) {
    return '${_shillings((plan.amountKes / plan.months).round())} a month';
  }
  return 'Valid for ${_length(plan)}';
}

/// "3 months", "1 day", "1 month + 2 days".
String _length(PurchasePlan plan) {
  if (plan.lifetime) return 'a lifetime';
  final parts = <String>[
    if (plan.months > 0) '${plan.months} ${plan.months == 1 ? 'month' : 'months'}',
    if (plan.days > 0) '${plan.days} ${plan.days == 1 ? 'day' : 'days'}',
  ];
  return parts.join(' + ');
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.plan,
    required this.bestValue,
    required this.starting,
    required this.enabled,
    required this.onTap,
  });

  final PurchasePlan plan;
  final bool bestValue;
  final bool starting;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      key: Key('plan-${plan.id}'),
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // A Wrap, not a Row: on a narrow screen the badge drops under
                    // the label instead of running off the edge.
                    Wrap(
                      spacing: 8,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          plan.label,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (plan.isTest) ...[
                          Container(
                            key: Key('test-mark-${plan.id}'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.orange.shade100,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              'Test',
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.orange.shade900,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                        if (bestValue) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.green.shade100,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              'Best value',
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.green.shade900,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    Text(
                      _subtitle(plan),
                      key: Key('plan-note-${plan.id}'),
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              starting
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : FilledButton(
                      key: Key('pay-${plan.id}'),
                      onPressed: enabled ? onTap : null,
                      child: Text(_shillings(plan.amountKes)),
                    ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Paystack sends the receipt to an email address, so one is needed. Offers the
/// address last paid with. From 2.1.8 the address is checked first: a 4-digit code
/// is emailed to it and typed here (skipped when this email was confirmed on this
/// device in the last day). Pops the confirmed email, or null when cancelled.
class _EmailDialog extends ConsumerStatefulWidget {
  const _EmailDialog({
    required this.plan,
    required this.initialEmail,
    required this.lastEmail,
  });

  final PurchasePlan plan;
  final String? initialEmail;
  final Future<String?> lastEmail;

  @override
  ConsumerState<_EmailDialog> createState() => _EmailDialogState();
}

class _EmailDialogState extends ConsumerState<_EmailDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialEmail ?? '',
  );
  final _codeController = TextEditingController();

  /// False while asking for the email, true once a code has been sent to it.
  bool _codeSent = false;
  bool _busy = false;
  String? _error;
  String? _notice;

  @override
  void initState() {
    super.initState();
    widget.lastEmail.then((email) {
      if (!mounted || email == null || _controller.text.isNotEmpty) return;
      _controller.text = email;
    }).catchError((Object _) {});
  }

  @override
  void dispose() {
    _controller.dispose();
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _sendCode() async {
    if (!_codeSent && !_formKey.currentState!.validate()) return;
    final email = _controller.text.trim();
    setState(() {
      _busy = true;
      _error = null;
    });
    final outcome = await ref.read(licensePurchaseServiceProvider).sendEmailCode(email);
    if (!mounted) return;
    if (outcome.ok && outcome.confirmed) {
      Navigator.pop(context, email);
      return;
    }
    setState(() {
      _busy = false;
      if (outcome.ok) {
        _codeSent = true;
        _codeController.clear();
        _notice = outcome.message;
      } else {
        _error = outcome.message;
      }
    });
  }

  Future<void> _confirmCode() async {
    final code = _codeController.text.trim();
    if (code.length != 4) {
      setState(() => _error = 'Enter the 4-digit code from the email.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final email = _controller.text.trim();
    final outcome = await ref.read(licensePurchaseServiceProvider).confirmEmailCode(email, code);
    if (!mounted) return;
    if (outcome.ok && outcome.confirmed) {
      Navigator.pop(context, email);
      return;
    }
    setState(() {
      _busy = false;
      _error = outcome.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text('${widget.plan.label} - ${_shillings(widget.plan.amountKes)}'),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!_codeSent) ...[
                const Text(
                  'Where should we send your receipt? We email a 4-digit code to '
                  'check the address, then you pay on the next page, by card or M-Pesa.',
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: const Key('purchase-email'),
                  controller: _controller,
                  keyboardType: TextInputType.emailAddress,
                  enableInteractiveSelection: true,
                  autofocus: true,
                  enabled: !_busy,
                  decoration: InputDecoration(
                    labelText: 'Email address',
                    suffixIcon: IconButton(
                      tooltip: 'Paste email',
                      icon: const Icon(Icons.content_paste),
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        try {
                          final data = await Clipboard.getData(Clipboard.kTextPlain);
                          if (!mounted || data?.text == null) return;
                          final email = data!.text!.trim();
                          _controller.value = TextEditingValue(
                            text: email,
                            selection: TextSelection.collapsed(offset: email.length),
                          );
                        } catch (_) {
                          if (!mounted) return;
                          messenger.showSnackBar(
                            const SnackBar(content: Text('Clipboard unavailable. Try long-pressing the email field.')),
                          );
                        }
                      },
                    ),
                  ),
                  validator: (value) {
                    final text = (value ?? '').trim();
                    if (text.isEmpty) return 'Enter your email address';
                    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(text)) {
                      return 'Enter a valid email address';
                    }
                    return null;
                  },
                  onFieldSubmitted: (_) => _busy ? null : _sendCode(),
                ),
              ] else ...[
                Text(
                  _notice ?? 'We sent a 4-digit code to ${_controller.text.trim()}. Check your spam folder too.',
                  key: const Key('purchase-code-info'),
                ),
                const SizedBox(height: 4),
                Text(
                  'Sent to ${_controller.text.trim()}. The code works for 15 minutes.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('purchase-email-code'),
                  controller: _codeController,
                  keyboardType: TextInputType.number,
                  autofocus: true,
                  enabled: !_busy,
                  maxLength: 4,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(labelText: '4-digit code'),
                  onSubmitted: (_) => _busy ? null : _confirmCode(),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  key: const Key('purchase-email-error'),
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        if (_codeSent) ...[
          TextButton(
            key: const Key('purchase-resend-code'),
            onPressed: _busy ? null : _sendCode,
            child: const Text('Send a new code'),
          ),
          TextButton(
            key: const Key('purchase-other-email'),
            onPressed: _busy
                ? null
                : () => setState(() {
                      _codeSent = false;
                      _error = null;
                      _notice = null;
                    }),
            child: const Text('Different email'),
          ),
          FilledButton(
            key: const Key('purchase-confirm-code'),
            onPressed: _busy ? null : _confirmCode,
            child: _busy ? const _DialogSpinner() : const Text('Continue to payment'),
          ),
        ] else
          FilledButton(
            key: const Key('purchase-continue'),
            onPressed: _busy ? null : _sendCode,
            child: _busy ? const _DialogSpinner() : const Text('Continue'),
          ),
      ],
    );
  }
}

class _DialogSpinner extends StatelessWidget {
  const _DialogSpinner();

  @override
  Widget build(BuildContext context) => const SizedBox(
        height: 18,
        width: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
}

/// Watches a payment until it is settled: opens Paystack's page, then asks the
/// server every few seconds. Closes itself with the outcome. Closing it by hand
/// leaves the payment remembered (see "Payment in progress"), never lost.
class _PaymentDialog extends ConsumerStatefulWidget {
  const _PaymentDialog({required this.purchase, required this.openPageAtStart});

  final PendingPurchase purchase;
  final bool openPageAtStart;

  @override
  ConsumerState<_PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends ConsumerState<_PaymentDialog> {
  static const _pollEvery = Duration(seconds: 3);

  Timer? _timer;
  bool _checking = false;
  PurchaseCheck _last = const PurchaseCheck(PurchaseCheckKind.pending);

  @override
  void initState() {
    super.initState();
    if (widget.openPageAtStart) {
      unawaited(ref.read(licensePurchaseServiceProvider).openPaymentPage(widget.purchase));
    }
    _timer = Timer.periodic(_pollEvery, (_) => _check());
    unawaited(_check());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _check() async {
    if (_checking) return;
    _checking = true;
    try {
      final result = await ref.read(licensePurchaseServiceProvider).check();
      if (!mounted) return;
      setState(() => _last = result);
      if (result.kind == PurchaseCheckKind.activated) {
        _timer?.cancel();
        Navigator.pop(context, PurchaseCheckKind.activated);
      } else if (result.kind == PurchaseCheckKind.failed) {
        _timer?.cancel();
      }
    } finally {
      _checking = false;
    }
  }

  String get _status => switch (_last.kind) {
    PurchaseCheckKind.pending || PurchaseCheckKind.none =>
      widget.openPageAtStart
          ? 'Finish paying on the secure page that just opened. This updates by itself - no need to come back and tap anything.'
          : 'Finish paying on the secure page (tap "Open payment page" if you closed it). This updates by itself.',
    PurchaseCheckKind.offline => _last.message ?? 'Waiting for a connection...',
    PurchaseCheckKind.problem => _last.message ?? 'Something went wrong. Trying again...',
    PurchaseCheckKind.failed => _last.message ?? 'The payment did not go through.',
    PurchaseCheckKind.activated => 'Payment confirmed - activating...',
  };

  @override
  Widget build(BuildContext context) {
    final failed = _last.kind == PurchaseCheckKind.failed;
    return AlertDialog(
      key: const Key('payment-dialog'),
      title: Text(failed ? 'Payment not completed' : 'Waiting for your payment'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${_shillings(widget.purchase.amountKes)} - ${widget.purchase.planLabel}',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          if (!failed) ...[const LinearProgressIndicator(), const SizedBox(height: 12)],
          Text(_status, key: const Key('payment-status')),
          if (!failed) ...[
            const SizedBox(height: 12),
            Text(
              'Closing this does not cancel anything - you can come back to it '
              'from this screen.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
      actions: [
        if (!failed) ...[
          TextButton(
            key: const Key('open-payment-page'),
            onPressed: () => ref
                .read(licensePurchaseServiceProvider)
                .openPaymentPage(widget.purchase),
            child: const Text('Open payment page'),
          ),
        ],
        TextButton(
          key: const Key('close-payment'),
          onPressed: () => Navigator.pop(context, _last.kind),
          child: Text(failed ? 'Choose a plan' : 'Close'),
        ),
      ],
    );
  }
}
