import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:image/image.dart' as img;

import '../../core/is_web.dart';
import '../../data/printing/receipt_branding.dart';
import '../../core/utils/money.dart';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'browser_print.dart';
import '../../data/printing/thermal_printer_service.dart';
import '../../data/repositories/payment_record_repository_impl.dart';
import '../../data/repositories/sale_item_repository_impl.dart';
import '../../data/repositories/sale_repository_impl.dart';
import '../../data/repositories/business_settings_repository_impl.dart';
import '../../data/repositories/user_repository_impl.dart';
import '../../domain/entities/business_settings.dart';
import '../../domain/entities/sale.dart';
import '../../domain/entities/sale_item.dart';
import '../../domain/services/refund_service.dart' show refundRoles;
import '../../domain/services/session_service.dart';
import '../../domain/services/paystack_payment_service.dart';

part 'receipt_screen.g.dart';

class ReceiptData {
  final Sale sale;
  final List<SaleItem> items;
  final BusinessSettings settings;
  /// Whoever rang the sale up - or, on a refund, whoever gave the money back.
  final String cashierName;

  /// On a refund: the number of the sale it gives back (null when that sale has not reached this device).
  final String? originalSaleNumber;

  /// On an ordinary sale: how much of it has been refunded so far (a positive amount, zero when none).
  final Money refundedTotal;

  /// On an M-Pesa (Manual) sale - paid to the shop's own till or paybill - the customer's M-Pesa code, printed as
  /// "Reference" (null otherwise).
  final String? mpesaReference;

  /// Chemist features (owner, 2026-12-11): end with "We wish you a quick recovery!" instead of "Thank you for shopping
  /// with us!". On by default while the shop has Chemist features on; the receipt screen has a tick box for it.
  final bool wishQuickRecovery;

  const ReceiptData({
    required this.sale,
    required this.items,
    required this.settings,
    required this.cashierName,
    this.originalSaleNumber,
    this.refundedTotal = const Money.zero(),
    this.mpesaReference,
    this.wishQuickRecovery = false,
  });

  /// This receipt, ending with the quick-recovery wish or the thank-you.
  ReceiptData withQuickRecovery(bool on) => ReceiptData(
        sale: sale,
        items: items,
        settings: settings,
        cashierName: cashierName,
        originalSaleNumber: originalSaleNumber,
        refundedTotal: refundedTotal,
        mpesaReference: mpesaReference,
        wishQuickRecovery: on,
      );

  static const thankYouLine = 'Thank you for shopping with us!';
  static const quickRecoveryLine = 'We wish you a quick recovery!';

  /// The receipt's last words before the support line.
  String get closingLine => wishQuickRecovery ? quickRecoveryLine : thankYouLine;

  bool get isRefund => sale.isRefund;

  /// 'Cashier' on a sale, 'Refunded by' on a refund.
  String get personLabel => isRefund ? 'Refunded by' : 'Cashier';

  /// 'Payment' on a sale, 'Paid back via' on a refund.
  String get paymentLabel => isRefund ? 'Paid back via' : 'Payment';

  // ---- a compact receipt (owner, 2026-12-10): the same lines on screen, in the PDF and on the thermal printer ----

  /// The receipt number as the receipt shows it: [shortReceiptNumber] of the sale's number (2.1.11).
  String get receiptNumberLine => 'Receipt #: ${shortReceiptNumber(sale.saleNumber)}';

  /// "Refund of: 9TJ4W" on a refund receipt, the original sale's short number - null when it is not known.
  String? get refundOfLine =>
      originalSaleNumber == null ? null : 'Refund of: ${shortReceiptNumber(originalSaleNumber!)}';

  /// The date and time of the sale: "9 Dec 2026 14:44".
  String get dateLine => DateFormat('d MMM yyyy HH:mm').format(sale.createdAt.toLocal());

  /// Who served, under the payment (owner, 2026-12-11): "Served by: Felix" ("Refunded by: Felix" on a refund).
  String get servedByLine => '${isRefund ? 'Refunded by' : 'Served by'}: $cashierName';

  /// The column labels over the items (owner, 2026-12-11).
  static const itemColumnLabels = (name: 'Name', qty: 'Qty', price: 'Price', amount: 'Amount');

  /// The items as table rows; the amounts without the currency (the TOTAL carries it), and no ".00" on a whole amount
  /// (2.1.11): "12,500", "12.50".
  List<({String name, String qty, String price, String amount})> get itemRows {
    final mixed = mixesRetailAndWholesale(items);
    String plain(Money m) => m.formatForReceipt(currency: '').replaceAll(RegExp(r'\s'), '');
    return [
      for (final item in items)
        (
          name: item.receiptName(mixed: mixed),
          qty: '${item.quantity}',
          price: plain(item.unitPrice),
          amount: plain(item.lineTotal),
        ),
    ];
  }

  /// The items for a printer of [charsPerLine] characters: [header] (the column labels) and [lines], the numbers
  /// right-aligned in their columns and a name wrapped (between words) within its own column. A name with a word too
  /// long for that column - or any name, on paper too narrow for one beside the numbers - gets its own line(s), across
  /// the paper, with the numbers under it: a name is never cut. When even the numbers are wider than the line, each
  /// name is followed by "quantity x price" and the amount (2.1.11).
  ({List<String> header, List<String> lines}) itemTable(int charsPerLine) {
    final rows = itemRows;
    const labels = itemColumnLabels;
    int widest(String label, Iterable<String> values) => values.fold(label.length, (w, v) => math.max(w, v.length));
    final qtyWidth = widest(labels.qty, rows.map((r) => r.qty));
    final priceWidth = widest(labels.price, rows.map((r) => r.price));
    final amountWidth = widest(labels.amount, rows.map((r) => r.amount));
    String spaced(String gap, String qty, String price, String amount) =>
        '$gap${qty.padLeft(qtyWidth)}$gap${price.padLeft(priceWidth)}$gap${amount.padLeft(amountWidth)}';
    // two spaces between the columns while that still leaves the names room, else one
    final gap = charsPerLine - spaced('  ', '', '', '').length >= 10 ? '  ' : ' ';
    String numbers(String qty, String price, String amount) => spaced(gap, qty, price, amount);
    final nameWidth = charsPerLine - numbers('', '', '').length;
    if (nameWidth < 0) {
      // The numbers alone are wider than the line (2.1.11: 22 big characters on 58 mm paper, and big amounts): each
      // name on its own line(s), then "quantity x price" with the amount at the right edge - the amount on a line of
      // its own when both don't fit. Nothing is ever cut.
      List<String> leftAndRight(String left, String right) => left.length + 1 + right.length <= charsPerLine
          ? [left + right.padLeft(charsPerLine - left.length)]
          : [left, right.padLeft(charsPerLine)];
      return (
        header: [labels.name, ...leftAndRight('${labels.qty} x ${labels.price}', labels.amount)],
        lines: [
          for (final row in rows) ...[
            ...wrapReceiptText(row.name, charsPerLine),
            ...leftAndRight('${row.qty} x ${row.price}', row.amount),
          ],
        ],
      );
    }
    bool fitsBeside(String name) =>
        nameWidth >= 6 && name.trim().split(RegExp(r'\s+')).every((word) => word.length <= nameWidth);
    return (
      header: nameWidth >= labels.name.length
          ? [labels.name.padRight(nameWidth) + numbers(labels.qty, labels.price, labels.amount)]
          : [labels.name, numbers(labels.qty, labels.price, labels.amount).padLeft(charsPerLine)],
      lines: [
        for (final row in rows)
          if (fitsBeside(row.name)) ...() {
            final name = wrapReceiptText(row.name, nameWidth);
            return [name.first.padRight(nameWidth) + numbers(row.qty, row.price, row.amount), ...name.skip(1)];
          }() else ...[
            ...wrapReceiptText(row.name, charsPerLine),
            numbers(row.qty, row.price, row.amount).padLeft(charsPerLine),
          ],
      ],
    );
  }

  /// How it was paid and the M-Pesa code, on one line: "Paid: M-Pesa | UL9HN5RA26", "Paid: Cash". Every M-Pesa way
  /// (STK prompt, the shop's own till or paybill, IntaSend) is just "M-Pesa" to the customer.
  String get paymentLine {
    final method = switch (sale.paymentMethod) {
      'paystack' || 'mpesa' || 'mpesa_manual' || 'intasend' => 'M-Pesa',
      _ => sale.paymentMethodLabel,
    };
    final reference = mpesaReference;
    return '${isRefund ? 'Paid back' : 'Paid'}: $method${reference == null ? '' : ' | $reference'}';
  }

  /// Subtotal and discount are shown only when there is a discount; otherwise the total says it all.
  bool get showsSubtotal => sale.discount.cents != 0;

  /// "Sale type: Wholesale" / "Retail and wholesale" - nothing for an ordinary retail sale (or a refund).
  String? get saleTypeLine {
    if (isRefund) return null;
    final label = saleTypeLabel(sale.saleType, items);
    return label.toLowerCase() == 'retail' || label.isEmpty ? null : 'Sale type: $label';
  }

  /// "Status: PENDING" when the sale is not paid yet - nothing for a paid sale (or a refund).
  String? get statusLine => isRefund || sale.status == 'paid' ? null : 'Status: ${sale.status.toUpperCase()}';

  /// A refund of a split cash + M-Pesa sale: how much of it goes back as cash and how much as M-Pesa (positive).
  ({Money cash, Money mpesa})? get refundSplit {
    final cash = sale.cashReceived;
    if (!isRefund || sale.paymentMethod != 'paystack' || cash == null) return null;
    return (cash: Money(-cash.cents), mpesa: Money(-(sale.total.cents - cash.cents)));
  }
}

/// The receipt number a receipt shows (owner, 2026-12-13: at most 5 letters / numbers): the last five letters and
/// numbers of the sale's full number - "E71CE7-20261211093149-TJ4W" shows as "9TJ4W", the same characters that end the
/// full number in Reports. A number of five characters or fewer is shown as it is. The barcode still carries the full
/// number.
String shortReceiptNumber(String saleNumber) {
  final number = saleNumber.trim();
  if (number.length <= 5) return number;
  final plain = number.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
  if (plain.isEmpty) return number.substring(number.length - 5);
  return plain.length <= 5 ? plain : plain.substring(plain.length - 5);
}

/// [text] in lines of at most [width] characters, broken between words (a word longer than a line is cut).
List<String> wrapReceiptText(String text, int width) {
  final lines = <String>[];
  var current = '';
  for (var word in text.trim().split(RegExp(r'\s+'))) {
    while (word.length > width) {
      if (current.isNotEmpty) {
        lines.add(current);
        current = '';
      }
      lines.add(word.substring(0, width));
      word = word.substring(width);
    }
    if (word.isEmpty) continue;
    if (current.isEmpty) {
      current = word;
    } else if (current.length + 1 + word.length <= width) {
      current = '$current $word';
    } else {
      lines.add(current);
      current = word;
    }
  }
  if (current.isNotEmpty || lines.isEmpty) lines.add(current);
  return lines;
}

@riverpod
Future<ReceiptData> receiptData(Ref ref, String saleId) async {
  final sale = await ref.watch(saleRepositoryProvider).findById(saleId);
  if (sale == null) throw StateError('Sale not found.');
  final items = await ref.watch(saleItemRepositoryProvider).forSale(saleId);
  final settings = await ref.watch(businessSettingsRepositoryProvider).get();
  final cashier = await ref.watch(userRepositoryProvider).findById(sale.userId);
  String? originalNumber;
  var refunded = const Money.zero();
  if (sale.isRefund) {
    final of = sale.refundOfSaleId;
    if (of != null) originalNumber = (await ref.watch(saleRepositoryProvider).findById(of))?.saleNumber;
  } else if (sale.isPaid) {
    final refunds = await ref.watch(saleRepositoryProvider).refundsOf(saleId);
    refunded = Money(refunds.fold<int>(0, (sum, r) => sum - r.total.cents));
  }
  String? reference;
  if (!sale.isRefund && (sale.paymentMethod == 'mpesa_manual' || sale.paymentMethod == 'paystack')) {
    final note = (await ref.watch(paymentRecordRepositoryProvider).forSale(saleId))?.referenceNote?.trim();
    if (sale.paymentMethod == 'mpesa_manual') {
      if (note != null && note.isNotEmpty) reference = note;
    } else {
      reference = darajaReceiptCode(note);
    }
  }
  return ReceiptData(
    sale: sale,
    items: items,
    settings: settings,
    cashierName: cashier?.name ?? 'Unknown',
    originalSaleNumber: originalNumber,
    refundedTotal: refunded,
    mpesaReference: reference,
  );
}

/// A paid gateway record may hold our sale reference or Safaricom's code.
/// Only the marked code belongs on the customer's receipt.
String? darajaReceiptCode(String? note) {
  const marker = 'daraja-receipt:';
  if (note == null || !note.startsWith(marker)) return null;
  final code = note.substring(marker.length);
  return code.isEmpty ? null : code;
}

class ReceiptScreen extends ConsumerStatefulWidget {
  final String saleId;
  final String returnPath;

  const ReceiptScreen({super.key, required this.saleId, this.returnPath = '/'});

  @override
  ConsumerState<ReceiptScreen> createState() => _ReceiptScreenState();
}

class _ReceiptScreenState extends ConsumerState<ReceiptScreen> {
  bool _thermalPrinting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_recoverDarajaReceipt());
    });
  }

  Future<void> _recoverDarajaReceipt() async {
    try {
      final data = await ref.read(receiptDataProvider(widget.saleId).future);
      if (!mounted || !data.sale.isPaid || data.sale.paymentMethod != 'paystack' || data.mpesaReference != null) return;
      final changed = await ref.read(paystackPaymentServiceProvider).recoverDarajaReceipt(data.sale);
      if (changed && mounted) ref.invalidate(receiptDataProvider(widget.saleId));
    } catch (_) {
      // A receipt must remain available offline even when its code cannot be fetched.
    }
  }

  /// The Chemist features tick box (owner, 2026-12-11): null until changed, which means ticked.
  bool? _quickRecovery;

  /// [data] as it is shown and printed: with Chemist features on, ending with the quick-recovery wish unless unticked.
  ReceiptData _shown(ReceiptData data) =>
      data.settings.chemistFeatures ? data.withQuickRecovery(_quickRecovery ?? true) : data;

  /// An administrator or a manager can refund a paid sale that still has something left to give back.
  bool _canRefund(ReceiptData data) {
    final user = ref.watch(sessionProvider);
    if (user == null || !refundRoles.contains(user.role)) return false;
    final sale = data.sale;
    return sale.isPaid && !sale.isRefund && data.refundedTotal < sale.total;
  }

  Future<void> _printThermal(ReceiptData data) async {
    setState(() => _thermalPrinting = true);
    try {
      await ref.read(thermalPrinterServiceProvider).printReceipt(data);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      if (mounted) setState(() => _thermalPrinting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dataAsync = ref.watch(receiptDataProvider(widget.saleId));

    // Deterministic back-navigation regardless of whatever's actually
    // sitting beneath this screen on the stack, rather than trusting
    // that go('/') + push('/receipt/...') always leaves a clean
    // ['/', receipt] stack for a plain pop to unwind correctly.
    // Concretely: the Paystack path backgrounds the app to an external
    // browser for checkout and resumes it afterward, a real edge case
    // for how the OS/engine can restore navigation state - forcing back
    // to '/' here means it doesn't matter what (if anything) got left
    // behind. Same PopScope pattern PaystackWaitingScreen already uses.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        context.go(widget.returnPath);
      },
      child: Scaffold(
        // The back arrow and the Dashboard button are always there: a receipt reached with go() (the refund screen
        // does that) has nothing underneath it, so the automatic back arrow would not be drawn and the only way out
        // would have been "New Sale".
        appBar: AppBar(
          leading: BackButton(
            key: const Key('receipt-back'),
            onPressed: () => context.go(widget.returnPath),
          ),
          title: const Text('Receipt'),
          actions: [
            IconButton(
              key: const Key('receipt-dashboard'),
              icon: const Icon(Icons.home),
              tooltip: 'Dashboard (Alt+Home)',
              onPressed: () => context.go('/'),
            ),
          ],
        ),
        body: dataAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) =>
              Center(child: Text('Failed to load receipt: $error')),
          data: (loaded) => Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: Card(
                  child: Padding(
                    // the receipt uses as much of its width as it can (owner, 2026-12-07)
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                    child: _ReceiptBody(data: _shown(loaded)),
                  ),
                ),
              ),
            ),
          ),
        ),
        bottomNavigationBar: dataAsync.maybeWhen(
          data: (loaded) {
            final data = _shown(loaded);
            return SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (data.settings.chemistFeatures)
                    CheckboxListTile(
                      key: const Key('receipt-quick-recovery'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: data.wishQuickRecovery,
                      onChanged: (value) => setState(() => _quickRecovery = value ?? true),
                      title: const Text('We wish you a quick recovery'),
                      subtitle: const Text('Untick to print "Thank you for shopping with us!" instead'),
                    ),
                  if (_canRefund(data))
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        key: const Key('receipt-refund-button'),
                        onPressed: () => context.push('/refund/${data.sale.id}'),
                        icon: const Icon(Icons.undo),
                        label: const Text('Refund'),
                      ),
                    ),
                  Row(
                children: [
                  Expanded(
                    // A browser tab can't open the raw TCP socket a
                    // network thermal printer needs - offering that
                    // button on web would only ever fail. The plan's
                    // own design for web is the browser's own print
                    // dialog instead, printing whatever's currently
                    // on screen (the receipt card above) rather than
                    // a second ESC/POS-formatted path.
                    child: isWeb
                        ? OutlinedButton.icon(
                            onPressed: printCurrentPage,
                            icon: const Icon(Icons.print_outlined),
                            label: const Text('Print'),
                          )
                        : OutlinedButton.icon(
                            onPressed: _thermalPrinting
                                ? null
                                : () => _printThermal(data),
                            icon: _thermalPrinting
                                ? const SizedBox(
                                    height: 18,
                                    width: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.receipt_long_outlined),
                            label: const Text('Print to thermal printer'),
                          ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Tooltip(
                      message: 'New sale (F2)',
                      child: FilledButton.icon(
                        onPressed: () {
                          // Same reasoning as the checkout success handlers:
                          // collapse to the dashboard first so New Sale
                          // isn't left as the only thing on the stack.
                          context.go('/');
                          context.push('/checkout/cart');
                        },
                        icon: const Icon(Icons.point_of_sale),
                        label: const Text('New Sale'),
                      ),
                    ),
                  ),
                ],
              ),
                ],
              ),
            ),
          );
          },
          orElse: () => null,
        ),
      ),
    );
  }
}

/// The size of the on-screen receipt's writing (the theme's ordinary size is 14).
const receiptScreenFontSize = 13.5;

class _ReceiptBody extends StatelessWidget {
  final ReceiptData data;

  const _ReceiptBody({required this.data});

  @override
  Widget build(BuildContext context) {
    // a little smaller than ordinary writing (owner, 2026-12-07), but not cramped (owner, 2026-12-11)
    final mono = Theme.of(context).textTheme.bodyMedium
        ?.copyWith(fontFamily: 'monospace', fontSize: receiptScreenFontSize);
    final sale = data.sale;
    return DefaultTextStyle(
      style: mono ?? const TextStyle(fontFamily: 'monospace'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            data.settings.businessName.toUpperCase(),
            key: const Key('receipt-business-name'),
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontWeight: FontWeight.bold,
              fontSize: 20,
            ),
          ),
          if (sale.isRefund)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'REFUND',
                key: Key('receipt-refund-title'),
                textAlign: TextAlign.center,
                style: TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.bold, fontSize: 18),
              ),
            ),
          for (final line in data.settings.receiptHeaderLines) Text(line, textAlign: TextAlign.center),
          const _SolidDivider(),
          Text(data.receiptNumberLine),
          Text(data.dateLine, key: const Key('receipt-date')),
          if (sale.isRefund) ...[
            if (data.refundOfLine != null) Text(data.refundOfLine!),
            if ((sale.refundReason ?? '').isNotEmpty) Text('Reason: ${sale.refundReason}'),
          ],
          if (sale.hasPrescription) ...[
            Text('Patient: ${sale.patientName ?? ''}'),
            Text('Prescription: ${sale.prescriptionNumber} (${sale.prescriberName ?? ''})'),
          ],
          // Name / Qty / Price / Amount over the items (owner, 2026-12-11), above the line (2.1.10, owner 2026-12-11)
          Table(
            key: const Key('receipt-items'),
            columnWidths: const {
              0: FlexColumnWidth(),
              1: IntrinsicColumnWidth(),
              2: IntrinsicColumnWidth(),
              3: IntrinsicColumnWidth(),
            },
            children: [
              TableRow(children: [
                _cell(ReceiptData.itemColumnLabels.name, bold: true),
                _cell(ReceiptData.itemColumnLabels.qty, bold: true, number: true),
                _cell(ReceiptData.itemColumnLabels.price, bold: true, number: true),
                _cell(ReceiptData.itemColumnLabels.amount, bold: true, number: true),
              ]),
              // the line under the labels, one piece per column so it runs across the whole table
              const TableRow(children: [_SolidDivider(), _SolidDivider(), _SolidDivider(), _SolidDivider()]),
              for (final row in data.itemRows)
                TableRow(children: [
                  _cell(row.name),
                  _cell(row.qty, number: true),
                  _cell(row.price, number: true),
                  _cell(row.amount, number: true),
                ]),
            ],
          ),
          const SizedBox(height: 4),
          if (data.showsSubtotal) ...[
            _AmountRow(
              'Subtotal',
              sale.subtotal.formatForReceipt(currency: data.settings.currency),
            ),
            _AmountRow(
              'Discount',
              sale.discount.formatForReceipt(currency: data.settings.currency),
            ),
          ],
          _AmountRow(
            'Total',
            sale.total.formatForReceipt(currency: data.settings.currency),
            bold: true,
            prominent: true,
          ),
          const _SolidDivider(),
          Text(data.paymentLine, key: const Key('receipt-payment')),
          if (sale.isRefund) ...[
            if (data.refundSplit case final split?) ...[
              _AmountRow('Cash back', split.cash.formatForReceipt(currency: data.settings.currency)),
              _AmountRow('M-Pesa back', split.mpesa.formatForReceipt(currency: data.settings.currency)),
            ],
          ] else if (sale.isSplitPayment) ...[
            _AmountRow(
              'Cash received',
              sale.cashReceived!.formatForReceipt(currency: data.settings.currency),
            ),
            _AmountRow(
              'Paid via M-Pesa',
              sale.gatewayPortion.formatForReceipt(currency: data.settings.currency),
            ),
          ] else if (sale.cashReceived != null) ...[
            _AmountRow(
              'Cash received',
              sale.cashReceived!.formatForReceipt(currency: data.settings.currency),
            ),
            _AmountRow(
              sale.cashWasShort ? 'Still owed' : 'Change due',
              sale.changeDueAbs!.formatForReceipt(currency: data.settings.currency),
            ),
          ],
          Text(data.servedByLine, key: const Key('receipt-served-by')),
          if (data.saleTypeLine case final line?) Text(line),
          if (data.statusLine case final line?) Text(line),
          if (!sale.isRefund) ...[
            if (data.refundedTotal.cents > 0)
              Text(
                'Refunded: ${data.refundedTotal.formatForReceipt(currency: data.settings.currency)}',
                key: const Key('receipt-refunded-total'),
              ),
          ],
          if (data.settings.receiptPaymentLine case final payTo?) ...[
            const _SolidDivider(),
            Text(
              payTo,
              key: const Key('receipt-pay-to'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ],
          const _SolidDivider(),
          Text(
            data.closingLine,
            key: const Key('receipt-closing'),
            textAlign: TextAlign.center,
          ),
          const Text(supportFooter, textAlign: TextAlign.center),
          // straight under the WhatsApp line (owner, 2026-12-11; it was under the barcode from 2026-12-07)
          const Text(
            poweredByLine,
            key: Key('receipt-powered-by'),
            textAlign: TextAlign.center,
            style: TextStyle(fontFamily: 'monospace', fontSize: 11),
          ),
          if ((data.settings.receiptFooter ?? '').isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              data.settings.receiptFooter!,
              textAlign: TextAlign.center,
              style: const TextStyle(fontStyle: FontStyle.italic),
            ),
          ],
          const SizedBox(height: 6),
          Image.memory(
            img.encodePng(receiptBarcode(sale.saleNumber)),
            semanticLabel:
                'Receipt barcode ${receiptBarcodeValue(sale.saleNumber)}',
          ),
        ],
      ),
    );
  }
}

/// One cell of the items table: numbers right-aligned with a little room before them.
Widget _cell(String text, {bool bold = false, bool number = false}) => Padding(
      padding: EdgeInsets.only(left: number ? 8 : 0, bottom: 2),
      child: Text(
        text,
        textAlign: number ? TextAlign.right : TextAlign.left,
        style: bold ? const TextStyle(fontWeight: FontWeight.bold) : null,
      ),
    );

class _AmountRow extends StatelessWidget {
  final String label;
  final String value;
  final bool bold;
  final bool prominent;

  const _AmountRow(
    this.label,
    this.value, {
    this.bold = false,
    this.prominent = false,
  });

  @override
  Widget build(BuildContext context) {
    final style = bold || prominent
        ? const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.bold)
        : null;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          prominent ? label.toUpperCase() : label,
          style: prominent ? style?.copyWith(fontSize: 17) : style,
        ),
        Text(value, style: prominent ? style?.copyWith(fontSize: 17) : style),
      ],
    );
  }
}

class _SolidDivider extends StatelessWidget {
  const _SolidDivider();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 5),
      child: Divider(height: 1, thickness: 1.4, color: Colors.black87),
    );
  }
}
