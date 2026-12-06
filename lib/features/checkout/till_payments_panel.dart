import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/utils/money.dart';
import '../../data/payments/payment_inbox_gateway.dart';
import '../../data/payments/platform_http_client.dart';
import '../../data/payments/wifi_till_gateway.dart';
import '../../domain/services/paystack_credentials_service.dart';
import '../../domain/services/till_matches.dart';
import '../../domain/services/till_sale_service.dart' show maxTillPaymentsPerSale, mpesaCodesIn;
import '../../domain/services/wifi_till_inbox.dart' show wifiTillFlagInShort;

/// "M-Pesa Till/Paybill" in the cart: the payments the shop phone passed on that no sale has used yet, refreshed by itself
/// every few seconds while it is on screen. Only the ones of exactly the sale total are shown (newest first); the ONLY one
/// of that amount, if it is new, is handed to [onAutoPay] so the sale completes by itself (see [tillMatches]). Two or more
/// are for the cashier to choose from: a tap puts that payment's M-Pesa code in [codeController], and the rest stay
/// suggested for the next sales until used or archived. Payments of other amounts are shown only when asked for. A
/// customer who paid in two or more payments (200, then 50 for a sale of 250): each is tapped, and their codes go in
/// [codeController] together, with what they add up to shown. The code can also be typed.
///
/// The list is the shop server's and, when a device of the shop receives the till phone's messages over the Wi-Fi, that
/// device's too: with no internet it is the Wi-Fi one alone (see WifiTillGateway).
class TillPaymentsPanel extends ConsumerStatefulWidget {
  const TillPaymentsPanel({
    super.key,
    required this.codeController,
    required this.codeFocus,
    required this.total,
    this.onAutoPay,
    this.refreshEvery = const Duration(seconds: 8),
  });

  final TextEditingController codeController;
  final FocusNode codeFocus;
  final Money total;

  /// Completes the sale with this payment. Null while it must not (a sale is being completed): nothing is tried then.
  final ValueChanged<TillPayment>? onAutoPay;
  final Duration refreshEvery;

  @override
  ConsumerState<TillPaymentsPanel> createState() => TillPaymentsPanelState();
}

class TillPaymentsPanelState extends ConsumerState<TillPaymentsPanel> {
  Timer? _timer;
  List<TillPayment>? _payments;
  int? _phones;
  String? _problem;

  /// Said without alarm: the list comes from the shop's Wi-Fi alone (no internet).
  String? _note;
  bool _loading = false;
  bool _showOthers = false;

  /// Payments already handed to [TillPaymentsPanel.onAutoPay] here: a refusal is said once, not tried every few seconds.
  final _tried = <String>{};

  @override
  void initState() {
    super.initState();
    widget.codeController.addListener(_codeChanged);
    reload();
    _timer = Timer.periodic(widget.refreshEvery, (_) => reload());
  }

  @override
  void didUpdateWidget(TillPaymentsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // a changed cart (or a sale no longer being completed) may make a payment fit now
    if (oldWidget.total != widget.total || (oldWidget.onAutoPay == null && widget.onAutoPay != null)) _autoPayLater();
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.codeController.removeListener(_codeChanged);
    super.dispose();
  }

  void _codeChanged() {
    if (mounted) setState(() {});
  }

  /// The amounts of the payments in the list, by code (for a sale paid with two or more of them).
  Map<String, Money> get amounts => {
        for (final payment in _payments ?? const <TillPayment>[])
          if (payment.amount != null) payment.code: payment.amount!,
      };

  /// A tap on a payment. One of exactly the sale total is the customer's whole payment: it alone is picked (a tap on it
  /// when it is the only one picked leaves it out again). Any other is a part: it is added to the parts picked, or left
  /// out again when it was picked.
  void _tap(TillPayment payment) {
    final picked = mpesaCodesIn(widget.codeController.text) ?? <String>[];
    final whole = payment.amount != null && payment.amount == widget.total;
    final List<String> next;
    if (whole) {
      next = picked.length == 1 && picked.single == payment.code ? <String>[] : [payment.code];
    } else if (picked.contains(payment.code)) {
      next = [for (final code in picked) if (code != payment.code) code];
    } else {
      // A payment of the whole total picked before is not one of the parts.
      final wholeCodes = {for (final p in _payments ?? const <TillPayment>[]) if (p.amount == widget.total) p.code};
      next = [for (final code in picked) if (!wholeCodes.contains(code)) code, payment.code];
      if (next.length > maxTillPaymentsPerSale) {
        _say('One sale can be paid with at most $maxTillPaymentsPerSale M-Pesa payments.');
        return;
      }
    }
    widget.codeController.text = next.join(', ');
    setState(() {});
  }

  /// What the picked payments add up to against the sale (shown when two or more are picked, or one of another amount).
  Widget? _pickedSummary(ThemeData theme, List<String> picked) {
    if (picked.isEmpty) return null;
    final known = amounts;
    if (picked.length == 1 && known[picked.single] == widget.total) return null;
    final parts = [for (final code in picked) known[code]];
    final String text;
    Color? color;
    if (parts.any((amount) => amount == null)) {
      text = 'Picked ${picked.length}: the amount of ${picked.where((c) => known[c] == null).join(', ')} is not in the list.';
      color = theme.colorScheme.error;
    } else {
      final paid = Money(parts.fold(0, (sum, amount) => sum + amount!.cents));
      final sum = '${parts.map((amount) => amount!.format()).join(' + ')}'
          '${parts.length > 1 ? ' = ${paid.format()}' : ''} of ${widget.total.format()}';
      if (paid.cents < widget.total.cents) {
        text = 'Picked: $sum. ${(widget.total - paid).format()} still owed: tap the customer\'s other payment.';
        color = theme.colorScheme.error;
      } else if (paid.cents > widget.total.cents) {
        text = 'Picked: $sum. ${(paid - widget.total).format()} more than the sale: give it back in cash.';
      } else {
        text = 'Picked: $sum. Paid in full: Complete Sale.';
        color = Colors.green.shade800;
      }
    }
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 4),
      child: Text(text, key: const Key('till-picked'), style: TextStyle(color: color, fontWeight: FontWeight.w600)),
    );
  }

  void _autoPayLater() => WidgetsBinding.instance.addPostFrameCallback((_) => _autoPay());

  /// Hands the one new payment of exactly the sale total over - unless the cashier picked or typed a code.
  void _autoPay() {
    final onAutoPay = widget.onAutoPay;
    final payments = _payments;
    if (!mounted || onAutoPay == null || payments == null) return;
    if (widget.codeController.text.trim().isNotEmpty) return;
    final auto = tillMatches(payments, widget.total, DateTime.now()).auto;
    // One that may be made up is never used by itself: the cashier sees why and decides.
    if (auto == null || auto.wifiFlags.isNotEmpty || !_tried.add(auto.code)) return;
    onAutoPay(auto);
  }

  /// Loads the list again (also called by the cart when a code turned out to be used or not there).
  Future<void> reload() async {
    if (_loading) return;
    _loading = true;
    try {
      final credentials = await ref.read(paystackCredentialsServiceProvider).load();
      if (!credentials.isConfigured) {
        if (mounted) {
          setState(() {
            _payments ??= const [];
            _problem = 'This device is not connected to the shop sync service yet. Open Settings > Sync & Invites while online.';
          });
        }
        return;
      }
      final wifi = ref.read(wifiTillGatewayProvider);
      // Both at once: the Wi-Fi answers in a moment, the shop server may take seconds.
      final overWifi = wifi.available ? _wifiList(wifi) : Future<List<TillPayment>?>.value(null);
      ({List<TillPayment> payments, int phones})? online;
      Object? onlineFailure;
      try {
        online = await ref
            .read(paymentInboxGatewayProvider)
            .list(baseUrl: credentials.baseUrl, apiKey: credentials.apiKey, hours: 6);
      } catch (e) {
        onlineFailure = e;
      }
      final local = await overWifi;
      if (online == null && local == null) throw onlineFailure!;
      if (!mounted) return;
      setState(() {
        _payments = mergeTillPayments(online?.payments ?? const [], local ?? const [])
            .where((p) => p.messageReceived && !p.isUsed && !p.isArchived)
            .toList();
        // A device receiving over the Wi-Fi is a shop phone passing messages on, too.
        _phones = online == null ? null : online.phones + (local == null ? 0 : 1);
        _problem = null;
        _note = online == null
            ? 'No internet: these are the payments the till phone sent over the shop\'s Wi-Fi. They can be checked and used '
                'as usual.'
            : null;
      });
      _autoPayLater();
    } on PaystackOfflineException {
      if (mounted) {
        setState(() {
          _payments ??= const [];
          _note = null;
          _problem = 'No internet: the payments cannot be loaded. Checking an M-Pesa payment needs the internet, or a device '
              'of the shop that receives the till phone\'s messages over the Wi-Fi (Settings > M-Pesa Till Phone).';
        });
      }
    } on PaystackException catch (e) {
      if (mounted) {
        setState(() {
          _payments ??= const [];
          _problem = e.message;
        });
      }
    } catch (_) {
      // Anything else (the device's keys could not be read, say): said plainly, and tried again on the next refresh.
      if (mounted) {
        setState(() {
          _payments ??= const [];
          _problem = 'The payments could not be loaded. Try again in a moment.';
        });
      }
    } finally {
      _loading = false;
    }
  }

  /// The Wi-Fi inbox's list, or null when it did not answer.
  Future<List<TillPayment>?> _wifiList(WifiTillGateway wifi) async {
    try {
      return await wifi.list(hours: 6);
    } catch (_) {
      return null;
    }
  }

  static final _time = DateFormat('d MMM, h:mm a');

  /// Asked when a payment is swiped from right to left: archive it (no longer suggested here, still in the shop's list)?
  Future<bool> _confirmArchive(TillPayment payment) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Archive this payment?'),
        content: Text(
          'Are you sure you want to archive this payment?\n'
          '${payment.payerName.isEmpty ? 'M-Pesa payment' : payment.payerName}, '
          '${payment.amount == null ? '' : '${payment.amount!.format()}, '}${payment.code}\n\n'
          'It will no longer be suggested at checkout. You can still see it in NexaPOS Lite: Settings > M-Pesa Till Phone.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Archive')),
        ],
      ),
    );
    if (yes != true || !mounted) return false;
    final wifi = ref.read(wifiTillGatewayProvider);
    try {
      if (payment.viaWifi) {
        // Only the Wi-Fi inbox has it for sure; the shop server may have it too.
        await wifi.archive(code: payment.code);
        unawaited(_archiveOnlineToo(payment.code));
      } else {
        final credentials = await ref.read(paystackCredentialsServiceProvider).load();
        await ref.read(paymentInboxGatewayProvider).archive(baseUrl: credentials.baseUrl, apiKey: credentials.apiKey, code: payment.code);
        if (wifi.available) unawaited(wifi.archive(code: payment.code).then((_) {}, onError: (_) {}));
      }
    } on PaystackOfflineException {
      _say('No internet: the payment could not be archived. Try again when this device is online.');
      return false;
    } on PaystackException catch (e) {
      _say(e.message);
      return false;
    } catch (_) {
      _say('The payment could not be archived. Try again in a moment.');
      return false;
    }
    return true;
  }

  Future<void> _archiveOnlineToo(String code) async {
    try {
      final credentials = await ref.read(paystackCredentialsServiceProvider).load();
      if (!credentials.isConfigured) return;
      await ref.read(paymentInboxGatewayProvider).archive(baseUrl: credentials.baseUrl, apiKey: credentials.apiKey, code: code);
    } catch (_) {
      // Not on the shop server (yet), or no internet: the Wi-Fi archive is what the list goes by meanwhile.
    }
  }

  void _archived(TillPayment payment) {
    final picked = mpesaCodesIn(widget.codeController.text);
    if (picked != null && picked.contains(payment.code)) {
      widget.codeController.text = [for (final code in picked) if (code != payment.code) code].join(', ');
    }
    setState(() => _payments = [for (final p in _payments ?? const <TillPayment>[]) if (p.code != payment.code) p]);
    _say('Archived: ${payment.payerName.isEmpty ? payment.code : payment.payerName}. It is no longer suggested here.');
  }

  void _say(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _row(ThemeData theme, TillPayment payment, List<String> picked) {
    final isPicked = picked.contains(payment.code);
    return Dismissible(
      key: Key('till-swipe-${payment.code}'),
      direction: DismissDirection.endToStart,
      confirmDismiss: (_) => _confirmArchive(payment),
      onDismissed: (_) => _archived(payment),
      background: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        alignment: Alignment.centerRight,
        decoration: BoxDecoration(color: theme.colorScheme.error, borderRadius: BorderRadius.circular(12)),
        child: Text('Archive', style: TextStyle(color: theme.colorScheme.onError, fontWeight: FontWeight.w700)),
      ),
      child: Card(
        key: Key('till-payment-${payment.code}'),
        margin: const EdgeInsets.only(bottom: 6),
        color: isPicked ? theme.colorScheme.primaryContainer : null,
        shape: isPicked
            ? RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: theme.colorScheme.primary, width: 2),
              )
            : null,
        child: ListTile(
          dense: true,
          title: Text(payment.payerName.isEmpty ? 'M-Pesa payment' : payment.payerName),
          subtitle: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: [
                    payment.code,
                    if (payment.paidAtText.isNotEmpty)
                      payment.paidAtText
                    else if (payment.receivedAt != null)
                      _time.format(payment.receivedAt!.toLocal()),
                  ].join(' · '),
                ),
                if (payment.amount != null && payment.amount == widget.total)
                  TextSpan(
                    text: ' · the sale total',
                    style: TextStyle(color: Colors.green.shade800, fontWeight: FontWeight.w600),
                  ),
                if (payment.viaWifi) const TextSpan(text: ' · via Wi-Fi'),
                // May be made up (the Wi-Fi device compared it with the shop server): the cashier sees it before using it.
                if (payment.wifiFlags.isNotEmpty)
                  TextSpan(
                    text: ' · Check it: ${payment.wifiFlags.map(wifiTillFlagInShort).join(', ')}',
                    style: TextStyle(color: theme.colorScheme.error, fontWeight: FontWeight.w700),
                  ),
              ],
            ),
          ),
          trailing: Text(
            payment.amount?.format() ?? '?',
            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          onTap: () => _tap(payment),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final picked = mpesaCodesIn(widget.codeController.text) ?? const <String>[];
    final payments = _payments;
    final total = widget.total;
    final fit = payments == null ? null : tillMatches(payments, total, DateTime.now());
    // A payment picked as a part (another amount) stays in sight while the other amounts are hidden.
    final shown = fit == null
        ? const <TillPayment>[]
        : [...fit.matches, for (final p in fit.others) if (_showOthers || picked.contains(p.code)) p];
    final summary = _pickedSummary(theme, picked);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'The customer pays your M-Pesa till or paybill from their phone. When their payment of the sale total reaches your '
          'shop phone, the sale completes by itself. If two or more payments of that amount have arrived, tap the '
          "customer's one, then Complete Sale. Paid in two or more payments (say 200, then 50)? Tap each of them. "
          "Needs the internet, or a device of the shop that receives the till phone's messages over the Wi-Fi.",
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        if (_problem != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(_problem!, key: const Key('till-problem'), style: TextStyle(color: theme.colorScheme.error)),
          )
        else if (_note != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(_note!, key: const Key('till-wifi-only')),
          )
        else if (_phones == 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'No shop phone passes M-Pesa messages on yet, so payments cannot be checked. An administrator sets one up in '
              'NexaPOS Lite: Settings > M-Pesa Till Phone.',
              key: const Key('till-no-phone'),
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        if (fit == null)
          const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('Loading the payments...'))
        else if (total.cents <= 0)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('Add items to the sale: the payment of its total shows here.'),
          )
        else if (fit.matches.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Waiting for a payment of ${total.format()}. It shows here a few seconds after the M-Pesa message reaches the '
              'shop phone.',
              key: const Key('till-waiting'),
            ),
          )
        else if (fit.matches.length > 1)
          Container(
            key: const Key('till-choose'),
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.tertiaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '${fit.matches.length} payments of ${total.format()} have arrived. Tap the one this customer made, then '
              'Complete Sale. The others stay here for the next sales.',
              style: TextStyle(color: theme.colorScheme.onTertiaryContainer),
            ),
          )
        else if (fit.auto == null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'This payment of ${total.format()} arrived more than ${tillAutoWindow.inMinutes} minutes ago, so it may be an '
              "earlier customer's. If it is this customer's, tap it, then Complete Sale.",
              key: const Key('till-older'),
            ),
          ),
        for (var i = 0; i < shown.length; i++) ...[
          if (fit != null && i == fit.matches.length)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 4),
              child: Text('Payments of other amounts:', style: theme.textTheme.bodySmall),
            ),
          _row(theme, shown[i], picked),
        ],
        ?summary,
        if (fit != null && fit.others.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const Key('till-others'),
              onPressed: () => setState(() => _showOthers = !_showOthers),
              child: Text(_showOthers
                  ? 'Hide the payments of other amounts'
                  : 'Paid a different amount, or in two or more payments? Show the other payments (${fit.others.length})'),
            ),
          ),
        if (shown.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text('Swipe a payment to the left to archive it: it is no longer suggested here.', style: theme.textTheme.bodySmall),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('till-refresh'),
            onPressed: reload,
            icon: const Icon(Icons.refresh),
            label: const Text('Refresh'),
          ),
        ),
        TextField(
          key: const Key('till-code'),
          controller: widget.codeController,
          focusNode: widget.codeFocus,
          textCapitalization: TextCapitalization.characters,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(
            labelText: 'M-Pesa code',
            hintText: 'Tap a payment above, or type the code (two or more: put a comma between them)',
            prefixIcon: Icon(Icons.receipt_long),
          ),
        ),
      ],
    );
  }
}

/// The shop server's payments and the Wi-Fi inbox's as one list, newest first: a code in both is the server's, but used
/// or archived when EITHER says so (a code used over the Wi-Fi while the internet was down is not used on the server yet).
List<TillPayment> mergeTillPayments(List<TillPayment> online, List<TillPayment> wifi) {
  final byCode = {for (final payment in wifi) payment.code: payment};
  final merged = <TillPayment>[];
  for (final payment in online) {
    final local = byCode.remove(payment.code);
    if (local == null || (payment.isUsed || !local.isUsed) && (payment.isArchived || !local.isArchived)) {
      merged.add(payment);
    } else {
      merged.add(TillPayment(
        code: payment.code,
        messageReceived: payment.messageReceived || local.messageReceived,
        amount: payment.amount ?? local.amount,
        payerName: payment.payerName,
        payerPhone: payment.payerPhone,
        accountRef: payment.accountRef,
        paidAtText: payment.paidAtText,
        receivedAt: payment.receivedAt,
        phoneLabel: payment.phoneLabel,
        usedOnSaleNumber: payment.usedOnSaleNumber ?? local.usedOnSaleNumber,
        usedAmount: payment.usedAmount ?? local.usedAmount,
        usedAt: payment.usedAt ?? local.usedAt,
        archivedAt: payment.archivedAt ?? local.archivedAt,
      ));
    }
  }
  merged.addAll(byCode.values);
  DateTime when(TillPayment p) => p.receivedAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  // Stable: the server's own order is kept between payments of the same time.
  final indexed = merged.asMap().entries.toList()
    ..sort((a, b) {
      final byTime = when(b.value).compareTo(when(a.value));
      return byTime != 0 ? byTime : a.key.compareTo(b.key);
    });
  return [for (final entry in indexed) entry.value];
}
