import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../domain/entities/user_role.dart';
import '../../domain/services/license_purchase_service.dart';
import '../../domain/services/license_service.dart';
import '../../domain/services/session_service.dart';
import 'purchase_section.dart';

/// The free trial (owner, 2026-12-04): 3 hours of NexaPOS, once per device, limited to this one device and to cash.
/// The license server decides the hours; this is only what the app says before asking it.
const freeTrialHours = 3;

const freeTrialCashOnlyMessage =
    'During the free trial NexaPOS takes cash only. Buy a license to take M-Pesa prompt and till payments.';

const freeTrialOneDeviceMessage =
    'The free trial is for this one device. Buy a license to add more devices to your shop.';

/// True while the free trial's limits apply on this device (one device, cash only - see
/// LicenseService.trialLimitsApply). Read again whenever the license changes, so buying a license lifts the limits at
/// once. False when it cannot be read: the shop's server holds the same limits anyway.
final freeTrialLimitsProvider = FutureProvider<bool>((ref) async {
  ref.watch(licenseChangeSignalProvider);
  try {
    return await ref.read(licenseServiceProvider).trialLimitsApply();
  } catch (_) {
    return false;
  }
});

/// Whether the dashboard's free-trial banner shows the plans. Shown at first; the person may fold them away, and a
/// "See plans" button anywhere else unfolds them again.
class FreeTrialPlansOpen extends Notifier<bool> {
  @override
  bool build() => true;

  void show() => state = true;

  void hide() => state = false;
}

final freeTrialPlansOpenProvider = NotifierProvider<FreeTrialPlansOpen, bool>(FreeTrialPlansOpen.new);

/// Takes the person to the plans: the dashboard's free-trial banner, unfolded. The plans live in that one place only,
/// so a payment that comes back from the payment page is picked up by exactly one screen.
void showFreeTrialPlans(BuildContext context, WidgetRef ref) {
  ref.read(freeTrialPlansOpenProvider.notifier).show();
  context.go('/');
}

/// "2 h 41 min left" - whole minutes, rounded up, so a fresh trial reads "3 h left".
String describeFreeTrialLeft(Duration left) {
  if (left <= Duration.zero) return 'Your free trial has ended';
  final minutes = (left.inSeconds / 60).ceil();
  final hours = minutes ~/ 60;
  final rest = minutes % 60;
  if (hours == 0) return '$rest min left';
  return rest == 0 ? '$hours h left' : '$hours h $rest min left';
}

/// A small note where something is locked during the free trial, with the way to the plans.
class FreeTrialLockNote extends ConsumerWidget {
  const FreeTrialLockNote({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final color = Colors.orange.shade800;
    final isAdmin = ref.watch(sessionProvider)?.role == UserRole.admin;
    return Container(
      key: const Key('free-trial-lock-note'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        border: Border.all(color: color.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.lock_outline, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(message),
                if (isAdmin)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      key: const Key('free-trial-see-plans'),
                      onPressed: () => showFreeTrialPlans(context, ref),
                      child: const Text('See plans'),
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Ask the shop owner to buy a license.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The dashboard's banner while the free trial runs: the time left, what the trial allows, and - for the shop's
/// administrator - the plans to buy a license right there (owner: "the payment options make them show as a banner").
/// Nothing at all for a device that is not on its trial. Buying hides it by itself: the license change reloads
/// [freeTrialLimitsProvider].
class FreeTrialBanner extends ConsumerWidget {
  const FreeTrialBanner({super.key, this.refreshEvery = const Duration(seconds: 15)});

  final Duration refreshEvery;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final limits = ref.watch(freeTrialLimitsProvider).value ?? false;
    if (!limits) return const SizedBox.shrink();
    return _FreeTrialBannerBody(refreshEvery: refreshEvery);
  }
}

class _FreeTrialBannerBody extends ConsumerStatefulWidget {
  const _FreeTrialBannerBody({required this.refreshEvery});

  final Duration refreshEvery;

  @override
  ConsumerState<_FreeTrialBannerBody> createState() => _FreeTrialBannerState();
}

class _FreeTrialBannerState extends ConsumerState<_FreeTrialBannerBody> {
  Duration? _left;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(widget.refreshEvery, (_) => _readLeft());
    _readLeft();
    _openPlansForAPaymentInProgress();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _readLeft() async {
    Duration? left;
    try {
      left = await ref.read(licenseServiceProvider).trialRemaining();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    setState(() => _left = left);
  }

  /// A payment started from the plans and left on the payment page (or come back from it in a browser) is picked up
  /// by the plans, so they are unfolded whenever one is waiting.
  Future<void> _openPlansForAPaymentInProgress() async {
    try {
      if (await ref.read(licensePurchaseServiceProvider).pending() != null && mounted) {
        ref.read(freeTrialPlansOpenProvider.notifier).show();
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(licenseChangeSignalProvider, (_, _) => _readLeft());
    final isAdmin = ref.watch(sessionProvider)?.role == UserRole.admin;
    final plansOpen = ref.watch(freeTrialPlansOpenProvider);
    final theme = Theme.of(context);
    final color = Colors.orange.shade800;
    final left = _left;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        key: const Key('free-trial-banner'),
        color: Color.alphaBlend(color.withValues(alpha: 0.10), theme.colorScheme.surface),
        shape: RoundedRectangleBorder(
          side: BorderSide(color: color),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.timer_outlined, color: color),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      left == null ? 'Free trial' : 'Free trial: ${describeFreeTrialLeft(left)}',
                      key: const Key('free-trial-left'),
                      style: theme.textTheme.titleMedium?.copyWith(color: color, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              const Text(
                'During the trial NexaPOS works on this one device and takes cash only. Buy a license to keep '
                'everything you enter, add more devices and take M-Pesa prompt and till payments.',
              ),
              if (!isAdmin)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('Ask the shop owner to buy a license.', style: theme.textTheme.bodySmall),
                )
              else ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: plansOpen
                      ? TextButton.icon(
                          key: const Key('free-trial-hide-plans'),
                          onPressed: () => ref.read(freeTrialPlansOpenProvider.notifier).hide(),
                          icon: const Icon(Icons.expand_less),
                          label: const Text('Hide plans'),
                        )
                      : FilledButton.icon(
                          key: const Key('free-trial-show-plans'),
                          onPressed: () => ref.read(freeTrialPlansOpenProvider.notifier).show(),
                          icon: const Icon(Icons.shopping_cart_outlined),
                          label: const Text('Buy a license'),
                        ),
                ),
                if (plansOpen) ...[
                  const SizedBox(height: 8),
                  // Buying here activates this device with the bought license: the trial's limits end at once, and
                  // the license starts when the trial would have ended, so no trial time is lost.
                  PurchaseSection(onActivated: () {}),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The activation screen's offer of the free trial - only on a device that can still have one (see
/// LicenseService.trialOffered). Asks first, because it is once only and the hours cannot be paused.
class FreeTrialOffer extends ConsumerStatefulWidget {
  const FreeTrialOffer({super.key, required this.onStarted, this.enabled = true});

  /// Called once the trial has started on this device (the activation screen then registers it with the shop's
  /// server, as after activating a key).
  final VoidCallback onStarted;

  /// False while the screen is busy with something else (activating a key).
  final bool enabled;

  @override
  ConsumerState<FreeTrialOffer> createState() => _FreeTrialOfferState();
}

class _FreeTrialOfferState extends ConsumerState<FreeTrialOffer> {
  bool _offered = false;
  bool _starting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    var offered = false;
    try {
      offered = await ref.read(licenseServiceProvider).trialOffered;
    } catch (_) {
      // No offer is better than a broken activation screen.
    }
    if (!mounted) return;
    setState(() => _offered = offered);
  }

  Future<void> _start() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Start your free trial?'),
        content: const SingleChildScrollView(
          child: Text(
            'You get $freeTrialHours hours of NexaPOS on this device, once. The $freeTrialHours hours start as soon '
            'as you tap Start and cannot be paused.\n\n'
            'During the trial:\n'
            '- Cash sales only. M-Pesa prompt and till payments open when you buy a license.\n'
            '- This device only. Other devices can join your shop once you buy a license.\n\n'
            'Everything you enter is kept when you buy a license.',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            key: const Key('free-trial-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Start free trial'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() {
      _starting = true;
      _error = null;
    });
    String? failure;
    try {
      final result = await ref.read(licenseServiceProvider).startTrial().timeout(const Duration(seconds: 45));
      failure = result.when(ok: (_) => null, failure: (message) => message);
    } on TimeoutException {
      failure = 'Starting the free trial is taking too long. Check your internet connection and try again.';
    } catch (_) {
      failure = 'The free trial could not start. Try again, or contact NexaPOS support.';
    }
    if (!mounted) return;
    if (failure == null) {
      widget.onStarted();
      setState(() => _starting = false);
      return;
    }
    setState(() {
      _starting = false;
      _error = failure;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_offered) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final color = theme.colorScheme.primary;
    return Container(
      key: const Key('free-trial-offer'),
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.timer_outlined, color: color),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'New to NexaPOS? Try it free for $freeTrialHours hours',
                  style: theme.textTheme.titleMedium?.copyWith(color: color, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          const Text('Once per device. Cash sales only, on this one device.'),
          const SizedBox(height: 12),
          FilledButton.tonalIcon(
            key: const Key('free-trial-start'),
            onPressed: (_starting || !widget.enabled) ? null : _start,
            icon: _starting
                ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.play_arrow),
            label: const Text('Start free trial'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, key: const Key('free-trial-error'), style: TextStyle(color: theme.colorScheme.error)),
          ],
        ],
      ),
    );
  }
}
