import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/services/chemist_settings.dart';
import '../../domain/services/expiry_service.dart';
import '../../domain/services/stock_service.dart' show expiryDateLabel;
import 'products_screen.dart' show allProductsProvider;

/// The batch of a product that sells next (Chemist features): the earliest expiry among the stock still on the shelf,
/// its batch number, and how many other batches are left. Owner, 2026-12-19: see a product's expiry date "in inventory
/// besides its listed price and also in cart ... and also the batch number if it was entered".
class ShelfExpiry {
  /// YYYY-MM-DD, as stored.
  final String expiryDate;
  final String? batchNumber;

  /// Other batches of the product still on the shelf (with a later expiry).
  final int otherBatches;

  const ShelfExpiry({required this.expiryDate, required this.batchNumber, required this.otherBatches});

  bool isExpiredOn(String today) => expiryDate.compareTo(today) < 0;

  /// Not expired yet, but expires on or before [soonLimit] (today plus the shop's warning days, see [shelfSoonLimit]) -
  /// the same window as the Expiring soon list. 2.1.16: shown in amber.
  bool isExpiringSoon(String today, String? soonLimit) =>
      soonLimit != null && !isExpiredOn(today) && expiryDate.compareTo(soonLimit) <= 0;

  /// "Exp 12-2027 · Batch B12 · +1 more batch" (or "Expired 11-2026 ...", or "Expires soon 01-2027 ..." within the
  /// warning days when [soonLimit] is given).
  String label({required String today, String? soonLimit}) => [
        '${isExpiredOn(today) ? 'Expired' : isExpiringSoon(today, soonLimit) ? 'Expires soon' : 'Exp'} '
            '${expiryDateLabel(expiryDate)}',
        if ((batchNumber ?? '').trim().isNotEmpty) 'Batch ${batchNumber!.trim()}',
        if (otherBatches == 1) '+1 more batch',
        if (otherBatches > 1) '+$otherBatches more batches',
      ].join(' · ');

  @override
  String toString() => 'ShelfExpiry($expiryDate, $batchNumber, +$otherBatches)';
}

/// Per product, the batch that sells next: of its batches with stock left, the earliest expiry (the earliest-expiry-out
/// rule the till follows); on the same expiry, the batch number first in order. Products with nothing dated on the
/// shelf are left out.
Map<String, ShelfExpiry> nextToSellByProduct(List<StockBatch> batches) {
  final byProduct = <String, List<StockBatch>>{};
  for (final batch in batches) {
    if (batch.remaining > 0) (byProduct[batch.productId] ??= []).add(batch);
  }
  return {
    for (final entry in byProduct.entries)
      entry.key: () {
        final sorted = [...entry.value]
          ..sort((a, b) {
            final byExpiry = a.expiryDate.compareTo(b.expiryDate);
            if (byExpiry != 0) return byExpiry;
            return (a.batchNumber ?? '').compareTo(b.batchNumber ?? '');
          });
        return ShelfExpiry(
          expiryDate: sorted.first.expiryDate,
          batchNumber: sorted.first.batchNumber,
          otherBatches: sorted.length - 1,
        );
      }(),
  };
}

/// Each product's next-to-sell batch, while Chemist features are on (empty otherwise). Worked out again whenever the
/// product list is (a sale, a stock change, an edit).
final shelfExpiryProvider = FutureProvider<Map<String, ShelfExpiry>>((ref) async {
  final settings = await ref.watch(chemistSettingsProvider.future);
  if (!settings.enabled) return const {};
  await ref.watch(allProductsProvider.future);
  return nextToSellByProduct(await ref.watch(expiryServiceProvider).batches());
});

/// Today on this till, YYYY-MM-DD (for "Expired").
String shelfToday(WidgetRef ref) => ref.read(expiryServiceProvider).today();

/// The last day that counts as "Expires soon", YYYY-MM-DD: today plus the warning days set in Settings > Chemist
/// features (the Expiring soon list's own window). Null while the settings have not loaded.
String? shelfSoonLimit(WidgetRef ref) {
  final settings = ref.watch(chemistSettingsProvider).value;
  if (settings == null) return null;
  final service = ref.read(expiryServiceProvider);
  return service.dayAfter(service.today(), settings.expiryWarningDays);
}

/// Amber, readable on a light and a dark screen (2.1.16: "Expires soon").
Color expiresSoonColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.light ? const Color(0xFFB45309) : const Color(0xFFFBBF24);

/// The expiry text in red when the batch has expired, in amber when it expires within the warning days, else in the
/// muted colour.
TextStyle? shelfExpiryStyle(BuildContext context, ShelfExpiry expiry, String today, {TextStyle? base, String? soonLimit}) {
  final scheme = Theme.of(context).colorScheme;
  final expired = expiry.isExpiredOn(today);
  final soon = expiry.isExpiringSoon(today, soonLimit);
  return (base ?? const TextStyle()).copyWith(
    color: expired ? scheme.error : soon ? expiresSoonColor(context) : null,
    fontWeight: expired || soon ? FontWeight.w600 : null,
  );
}

/// One product's batches still on the shelf, the earliest expiry first.
final productShelfBatchesProvider = FutureProvider.autoDispose.family<List<StockBatch>, String>((ref, productId) async {
  final batches = await ref.watch(expiryServiceProvider).batches(productId: productId);
  return batches.where((b) => b.remaining > 0).toList()
    ..sort((a, b) {
      final byExpiry = a.expiryDate.compareTo(b.expiryDate);
      return byExpiry != 0 ? byExpiry : (a.batchNumber ?? '').compareTo(b.batchNumber ?? '');
    });
});

/// Editing a product (Chemist features): its current expiry dates and batch numbers, as received with its stock
/// (owner, 2026-12-19: "even when editing a product make me see its current expiry date if it was entered"). Read
/// only - a new batch comes in with Adjust stock.
class ShelfBatchesPanel extends ConsumerWidget {
  const ShelfBatchesPanel({super.key, required this.productId});

  final String productId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final today = shelfToday(ref);
    final batches = ref.watch(productShelfBatchesProvider(productId));
    return Card(
      key: const Key('product-shelf-batches'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Expiry dates on the shelf', style: theme.textTheme.titleSmall),
            const SizedBox(height: 6),
            ...batches.when(
              loading: () => const [LinearProgressIndicator()],
              error: (error, _) => [Text('Could not read the batches: $error')],
              data: (list) => list.isEmpty
                  ? [
                      Text(
                        'No expiry date entered for this product\'s stock. Add stock with its expiry date in Adjust '
                        'stock.',
                        style: theme.textTheme.bodySmall,
                      ),
                    ]
                  : [
                      for (final batch in list)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            '${batch.isExpiredOn(today) ? 'Expired' : 'Exp'} ${expiryDateLabel(batch.expiryDate)}'
                            ' · ${batch.batchLabel} · ${batch.remaining} left',
                            key: Key('product-shelf-batch-${batch.batchNumber}-${batch.expiryDate}'),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: batch.isExpiredOn(today) ? theme.colorScheme.error : null,
                              fontWeight: batch.isExpiredOn(today) ? FontWeight.w600 : null,
                            ),
                          ),
                        ),
                    ],
            ),
          ],
        ),
      ),
    );
  }
}
