import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/product.dart';
import '../../domain/entities/user_role.dart';
import '../../domain/services/chemist_settings.dart';
import '../../domain/services/expiry_service.dart';
import '../../domain/services/session_service.dart';
import '../../domain/services/stock_service.dart' show expiryDateLabel;
import 'product_form_sheet.dart';
import 'products_screen.dart' show allProductsProvider;
import 'shelf_expiry.dart';

/// Expiring soon (Chemist features; every role - a cashier sees the list but cannot write stock off): every batch with stock left that has expired or
/// expires within the shop's warning days, the earliest first. An expired batch can be written off - an ordinary stock
/// adjustment of what is left of it, with a note naming the batch.
///
/// 2.1.16: a search box (by medicine name or batch number), and tapping a medicine opens it - the product form for an
/// administrator or a manager, its price, stock and batches for a cashier (who cannot edit products).
class ExpiringSoonScreen extends ConsumerStatefulWidget {
  const ExpiringSoonScreen({super.key});

  @override
  ConsumerState<ExpiringSoonScreen> createState() => _ExpiringSoonScreenState();
}

class _ExpiringSoonScreenState extends ConsumerState<ExpiringSoonScreen> {
  Future<List<StockBatch>>? _batches;
  int? _days;
  bool _writingOff = false;
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// The batches whose medicine name or batch number contains what was typed (any capitals).
  static List<StockBatch> matching(List<StockBatch> batches, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return batches;
    return [
      for (final batch in batches)
        if (batch.productName.toLowerCase().contains(q) || (batch.batchNumber ?? '').toLowerCase().contains(q)) batch,
    ];
  }

  Future<void> _open(StockBatch batch) async {
    final products = await ref.read(allProductsProvider.future);
    if (!mounted) return;
    Product? product;
    for (final p in products) {
      if (p.id == batch.productId) product = p;
    }
    if (product == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('This medicine is no longer in the inventory.')),
      );
      return;
    }
    if (_canWriteOff) {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => ProductFormSheet(existing: product),
      );
      ref.invalidate(allProductsProvider);
    } else {
      final shown = product;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          key: const Key('expiring-product-details'),
          title: Text(shown.name),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Price ${shown.retailPrice.format()} · ${shown.stockQty} in stock'),
                const SizedBox(height: 12),
                ShelfBatchesPanel(productId: shown.id),
              ],
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close'))],
        ),
      );
    }
    if (mounted) setState(() => _load(_days!));
  }

  void _load(int days) {
    _days = days;
    _batches = ref.read(expiryServiceProvider).expiringSoon(withinDays: days);
  }

  bool get _canWriteOff => ref.read(sessionProvider.notifier).can(const {UserRole.admin, UserRole.manager});

  Future<void> _writeOff(StockBatch batch) async {
    if (!_canWriteOff) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Write off expired stock?'),
        content: Text(
          '${batch.remaining} of ${batch.productName} (${batch.batchLabel.toLowerCase()}, expired '
          '${expiryDateLabel(batch.expiryDate)}) will be taken off the stock.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          FilledButton(
            key: const Key('confirm-write-off'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Write off'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _writingOff = true);
    final result = await ref.read(expiryServiceProvider).writeOff(batch, userId: ref.read(sessionProvider)?.id);
    if (!mounted) return;
    final message = result.when(
      ok: (count) => '$count of ${batch.productName} written off.',
      failure: (message) => message,
    );
    setState(() {
      _writingOff = false;
      _load(_days!);
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(chemistSettingsProvider).value;
    if (settings != null && settings.enabled && _days != settings.expiryWarningDays) {
      _load(settings.expiryWarningDays);
    }
    final expiry = ref.read(expiryServiceProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Expiring Soon')),
      body: settings == null
          ? const Center(child: CircularProgressIndicator())
          : !settings.enabled
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('Chemist features are off. An administrator can turn them on in Settings.',
                        textAlign: TextAlign.center),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () async {
                    setState(() => _load(settings.expiryWarningDays));
                    await _batches;
                  },
                  child: FutureBuilder<List<StockBatch>>(
                    future: _batches,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return ListView(children: [
                          Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text('Could not read the batches: ${snapshot.error}'),
                          ),
                        ]);
                      }
                      final batches = snapshot.data;
                      if (batches == null) return const Center(child: CircularProgressIndicator());
                      final today = expiry.today();
                      final shown = matching(batches, _query);
                      return ListView(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                        children: [
                          Text(
                            'Stock that has expired or expires in the next ${settings.expiryWarningDays} days. '
                            'The earliest expiry is taken to be sold first.',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          const SizedBox(height: 8),
                          if (batches.isNotEmpty)
                            TextField(
                              key: const Key('expiring-search'),
                              controller: _search,
                              decoration: InputDecoration(
                                prefixIcon: const Icon(Icons.search),
                                hintText: 'Search by medicine or batch',
                                isDense: true,
                                border: const OutlineInputBorder(),
                                suffixIcon: _query.isEmpty
                                    ? null
                                    : IconButton(
                                        icon: const Icon(Icons.clear),
                                        tooltip: 'Clear the search',
                                        onPressed: () => setState(() {
                                          _search.clear();
                                          _query = '';
                                        }),
                                      ),
                              ),
                              onChanged: (value) => setState(() => _query = value),
                            ),
                          if (batches.isEmpty)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 32),
                              child: Center(child: Text('Nothing is expiring soon.')),
                            )
                          else if (shown.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 32),
                              child: Center(child: Text('No medicine matches "${_query.trim()}".')),
                            ),
                          for (final batch in shown)
                            _BatchTile(
                              batch: batch,
                              expired: batch.isExpiredOn(today),
                              canWriteOff: _canWriteOff,
                              onWriteOff: _writingOff ? null : () => _writeOff(batch),
                              onOpen: () => _open(batch),
                            ),
                        ],
                      );
                    },
                  ),
                ),
    );
  }
}

class _BatchTile extends StatelessWidget {
  const _BatchTile({
    required this.batch,
    required this.expired,
    required this.canWriteOff,
    required this.onWriteOff,
    required this.onOpen,
  });

  final StockBatch batch;
  final bool expired;
  final bool canWriteOff;
  final VoidCallback? onWriteOff;

  /// Tapping the medicine opens it.
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      key: Key('batch-${batch.productId}-${batch.batchNumber}-${batch.expiryDate}'),
      margin: const EdgeInsets.only(top: 8),
      child: ListTile(
        title: Text(batch.productName),
        subtitle: Text(
          '${batch.batchLabel} - ${expired ? 'expired' : 'expires'} ${expiryDateLabel(batch.expiryDate)}\n'
          '${batch.remaining} left',
        ),
        isThreeLine: true,
        onTap: onOpen,
        leading: Icon(expired ? Icons.error : Icons.schedule, color: expired ? scheme.error : expiresSoonColor(context)),
        trailing: expired && canWriteOff
            ? OutlinedButton(onPressed: onWriteOff, child: const Text('Write off'))
            : null,
      ),
    );
  }
}
