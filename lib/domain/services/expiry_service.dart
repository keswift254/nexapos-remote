import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/providers.dart';
import '../../core/result.dart';
import '../../core/utils/clock.dart';
import '../../data/local/database.dart';
import 'stock_service.dart';

/// One batch of a product as received (Chemist features): its number, its expiry date and how much of it is still on
/// the shelf.
class StockBatch {
  final String productId;
  final String productName;
  final String? batchNumber;

  /// YYYY-MM-DD.
  final String expiryDate;
  final int received;
  final int remaining;

  const StockBatch({
    required this.productId,
    required this.productName,
    required this.batchNumber,
    required this.expiryDate,
    required this.received,
    required this.remaining,
  });

  /// Expired on [today] (YYYY-MM-DD): a medicine is good up to and including its expiry date.
  bool isExpiredOn(String today) => expiryDate.compareTo(today) < 0;

  String get batchLabel => (batchNumber ?? '').isEmpty ? 'No batch number' : 'Batch $batchNumber';

  @override
  String toString() => 'StockBatch($productName, $batchNumber, $expiryDate, $remaining/$received)';
}

/// What one batch received, before it is known how much is left.
class ReceivedBatch {
  final String? batchNumber;
  final String expiryDate;
  final int received;

  const ReceivedBatch({required this.batchNumber, required this.expiryDate, required this.received});
}

/// How much of each batch is left when a product has [stock] on the shelf.
///
/// Cashiers never say which batch they sell: the earliest expiry is taken to go out first, the rule chemists follow.
/// So what is still on the shelf is the LATEST-expiring stock: fill the batches from the latest expiry back, each up to
/// what it received, until [stock] is used up. Stock received without an expiry date (before the switch, or typed
/// without one) is taken to have gone out first, so a batch is never shown as smaller than it may really be - the list
/// errs on the side of warning. Returns the batches in the order given, with remaining filled in.
List<int> remainingPerBatch(List<ReceivedBatch> batches, int stock) {
  final order = List<int>.generate(batches.length, (i) => i)
    ..sort((a, b) {
      final byExpiry = batches[b].expiryDate.compareTo(batches[a].expiryDate);
      if (byExpiry != 0) return byExpiry;
      return (batches[b].batchNumber ?? '').compareTo(batches[a].batchNumber ?? '');
    });
  final remaining = List<int>.filled(batches.length, 0);
  var left = stock < 0 ? 0 : stock;
  for (final i in order) {
    if (left == 0) break;
    final take = batches[i].received < left ? batches[i].received : left;
    remaining[i] = take;
    left -= take;
  }
  return remaining;
}

final expiryServiceProvider = Provider<ExpiryService>(
  (ref) => ExpiryService(ref.watch(appDatabaseProvider), ref.watch(stockServiceProvider), ref.watch(clockProvider)),
);

class ExpiryService {
  final AppDatabase _db;
  final StockService _stockService;
  final Clock _clock;

  ExpiryService(this._db, this._stockService, this._clock);

  /// Today on this till (its own calendar day), YYYY-MM-DD.
  String today() => DateFormat('yyyy-MM-dd').format(_clock.now().toLocal());

  /// [today] plus [days], YYYY-MM-DD.
  String dayAfter(String today, int days) {
    final parts = today.split('-').map(int.parse).toList();
    return DateFormat('yyyy-MM-dd').format(DateTime.utc(parts[0], parts[1], parts[2] + days));
  }

  /// Every batch of every product in the shop that has been received with an expiry date, with what is left of it.
  /// [productId] limits it to one product.
  Future<List<StockBatch>> batches({String? productId}) async {
    final rows = await _db.customSelect(
      'SELECT m.product_id, p.name, p.stock_qty, m.batch_number, m.expiry_date, SUM(m.quantity) AS received '
      'FROM stock_movements m JOIN products p ON p.id = m.product_id '
      'WHERE m.expiry_date IS NOT NULL AND m.quantity > 0 AND m.deleted_at IS NULL AND p.deleted_at IS NULL '
      // only stock received after the product's latest re-dating (StockService.redateShelfStock): a movement taking
      // stock out never carries an expiry date otherwise
      'AND m.created_at >= COALESCE((SELECT MAX(r.created_at) FROM stock_movements r WHERE r.product_id = m.product_id '
      "AND r.expiry_date IS NOT NULL AND r.quantity < 0 AND r.deleted_at IS NULL), '') "
      "AND p.status = 'active' ${productId == null ? '' : 'AND m.product_id = ? '}"
      'GROUP BY m.product_id, m.batch_number, m.expiry_date',
      variables: [if (productId != null) Variable.withString(productId)],
    ).get();
    final byProduct = <String, List<QueryRow>>{};
    for (final row in rows) {
      (byProduct[row.read<String>('product_id')] ??= []).add(row);
    }
    final result = <StockBatch>[];
    for (final entry in byProduct.entries) {
      final received = [
        for (final row in entry.value)
          ReceivedBatch(
            batchNumber: row.readNullable<String>('batch_number'),
            expiryDate: row.read<String>('expiry_date'),
            received: row.read<int>('received'),
          ),
      ];
      final left = remainingPerBatch(received, entry.value.first.read<int>('stock_qty'));
      for (var i = 0; i < received.length; i++) {
        result.add(StockBatch(
          productId: entry.key,
          productName: entry.value.first.read<String>('name'),
          batchNumber: received[i].batchNumber,
          expiryDate: received[i].expiryDate,
          received: received[i].received,
          remaining: left[i],
        ));
      }
    }
    return result;
  }

  /// Batches with stock left that have expired or expire within [withinDays] days, the earliest first.
  Future<List<StockBatch>> expiringSoon({required int withinDays}) async {
    final limit = dayAfter(today(), withinDays);
    final soon = [
      for (final batch in await batches())
        if (batch.remaining > 0 && batch.expiryDate.compareTo(limit) <= 0) batch,
    ]..sort((a, b) {
        final byDate = a.expiryDate.compareTo(b.expiryDate);
        return byDate != 0 ? byDate : a.productName.toLowerCase().compareTo(b.productName.toLowerCase());
      });
    return soon;
  }

  /// Takes an expired batch off the stock: an ordinary stock adjustment of what is left of it, with a note naming the
  /// batch. What is left is worked out again first, so a sale made since the list was shown is not written off twice.
  Future<Result<int>> writeOff(StockBatch batch, {String? userId}) async {
    if (!batch.isExpiredOn(today())) {
      return const Result.failure('Only expired stock can be written off here.');
    }
    final current = (await batches(productId: batch.productId)).where(
      (b) => b.batchNumber == batch.batchNumber && b.expiryDate == batch.expiryDate,
    );
    final remaining = current.isEmpty ? 0 : current.first.remaining;
    if (remaining <= 0) return const Result.failure('Nothing of this batch is left in stock.');
    final batchWords = (batch.batchNumber ?? '').isEmpty ? 'no batch number' : 'batch ${batch.batchNumber}';
    final moved = await _stockService.applyMovement(
      productId: batch.productId,
      movementType: 'adjustment',
      delta: -remaining,
      note: 'Expired stock written off ($batchWords, expired ${expiryDateLabel(batch.expiryDate)})',
      userId: userId,
    );
    return moved.when(ok: (_) => Result.ok(remaining), failure: Result.failure);
  }
}
