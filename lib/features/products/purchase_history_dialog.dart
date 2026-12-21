import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/providers.dart';
import '../../data/local/database.dart' show StockMovement;
import '../../domain/entities/product.dart';
import '../../domain/services/stock_purchase_date.dart';

class PurchaseHistoryRow {
  const PurchaseHistoryRow(this.label, this.quantity);
  final String label;
  final int quantity;
}

List<PurchaseHistoryRow> summarizePurchaseHistory(
  List<StockMovement> movements,
) {
  final totals = <String, int>{};
  final labels = <String, String>{};
  for (final movement in movements) {
    if (movement.movementType != 'purchase' || movement.quantity <= 0) continue;
    final purchased = stockPurchaseDateFromNote(movement.note);
    final recorded = DateTime.tryParse(movement.createdAt)?.toLocal();
    final key =
        purchased ??
        'unknown:${recorded == null ? movement.id : DateFormat('yyyy-MM-dd').format(recorded)}';
    totals.update(
      key,
      (value) => value + movement.quantity,
      ifAbsent: () => movement.quantity,
    );
    labels[key] = purchased == null
        ? recorded == null
              ? 'Purchase date not recorded'
              : 'Recorded ${DateFormat('d MMM yyyy').format(recorded)} · purchase date not recorded'
        : DateFormat('d MMM yyyy').format(DateTime.parse(purchased));
  }
  final dates = totals.keys.toList()
    ..sort((a, b) {
      final aUnknown = a.startsWith('unknown:');
      final bUnknown = b.startsWith('unknown:');
      if (aUnknown != bUnknown) return aUnknown ? 1 : -1;
      return b.compareTo(a);
    });
  return [
    for (final date in dates) PurchaseHistoryRow(labels[date]!, totals[date]!),
  ];
}

class PurchaseHistoryDialog extends ConsumerWidget {
  const PurchaseHistoryDialog({super.key, required this.product});

  final Product product;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AlertDialog(
    title: Text('Purchase history: ${product.name}'),
    content: SizedBox(
      width: 480,
      height: MediaQuery.sizeOf(context).height * 0.5,
      child: FutureBuilder<List<StockMovement>>(
        future: ref
            .read(appDatabaseProvider)
            .stockMovementsDao
            .forProduct(product.id),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return const Text('Could not load purchase history.');
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final rows = summarizePurchaseHistory(snapshot.data!);
          if (rows.isEmpty) {
            return const Text('No stock purchases recorded for this product.');
          }
          return ListView.builder(
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final row = rows[index];
              return ListTile(
                title: Text(row.label),
                trailing: Text('${row.quantity} purchased'),
              );
            },
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
    ],
  );
}
