import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/providers.dart';
import '../../core/result.dart';
import '../../core/utils/clock.dart';
import '../../core/utils/id_generator.dart';
import '../../data/local/database.dart';
import '../../data/local/daos/products_dao.dart';
import '../../data/local/daos/stock_movements_dao.dart';
import '../../data/local/sync_metadata.dart';

import 'package:drift/drift.dart' show Value;

import 'stock_purchase_date.dart';

part 'stock_service.g.dart';

@Riverpod(keepAlive: true)
StockService stockService(Ref ref) {
  final db = ref.watch(appDatabaseProvider);
  return StockService(
    db,
    db.productsDao,
    db.stockMovementsDao,
    ref.watch(syncMetadataProvider),
    ref.watch(clockProvider),
    ref.watch(idGeneratorProvider),
  );
}

/// A batch number as a pharmacy writes it ("BN2311A"): short text.
const maxBatchNumberLength = 40;

/// YYYY-MM-DD and a real calendar date (2026-02-30 is not).
bool isExpiryDate(String value) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value);
  if (match == null) return false;
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  final date = DateTime.utc(year, month, day);
  return year >= 2000 &&
      year <= 2200 &&
      date.year == year &&
      date.month == month &&
      date.day == day;
}

/// The last day of [month] in [year], as stored: 2026-02 -> "2026-02-28", 2028-02 -> "2028-02-29".
String endOfMonthExpiry(int year, int month) {
  final last = DateTime.utc(year, month + 1, 0).day;
  return '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-${last.toString().padLeft(2, '0')}';
}

/// An expiry date as the app shows it: month and year, MM-YYYY ("12-2027"), as printed on a medicine pack (owner,
/// 2026-12-10). It is stored as YYYY-MM-DD - the month's last day since 2.1.6, so the medicine counts as good through
/// that month - and the stored form never changes (it sorts, compares and syncs as it is). A date stored by 2.1.5 with
/// another day shows its month and year too. Anything that is not a date comes back as it is.
String expiryDateLabel(String stored) {
  if (!isExpiryDate(stored)) return stored;
  return '${stored.substring(5, 7)}-${stored.substring(0, 4)}';
}

/// What is stored (YYYY-MM-DD, the month's last day) for an expiry typed as month and year: MM-YYYY, a one-digit month,
/// and / or . or a space between ("12-2027", "3/2027"). A full date (DD-MM-YYYY, as 2.1.5 took) is taken as its month.
/// '' for nothing typed. Anything else comes back as typed, so saving it says it is not a real date.
String expiryDateForStorage(String typed) {
  final text = typed.trim();
  final monthYear = RegExp(r'^(\d{1,2})[-/. ](\d{4})$').firstMatch(text);
  final full = RegExp(r'^(\d{1,2})[-/.](\d{1,2})[-/.](\d{4})$')
      .firstMatch(text);
  final month = int.tryParse((monthYear?.group(1) ?? full?.group(2)) ?? '');
  final year = int.tryParse((monthYear?.group(2) ?? full?.group(3)) ?? '');
  if (month == null ||
      year == null ||
      month < 1 ||
      month > 12 ||
      year < 2000 ||
      year > 2200) {
    return text;
  }
  if (full != null) {
    // a day that does not exist (31-02-2027) is still not a date
    final day = int.parse(full.group(1)!);
    final date = DateTime.utc(year, month, day);
    if (day < 1 || date.month != month) return text;
  }
  return endOfMonthExpiry(year, month);
}

/// The single write path for products.stock_qty, for every caller:
/// checkout, manual stock adjustment, and product creation with an
/// initial quantity alike. No other code in this app is allowed to
/// touch stock_qty directly - see products_table.dart and
/// stock_movements_table.dart for why that invariant is what makes
/// stock_qty provably "replay stock_movements and sum".
class StockService {
  final AppDatabase _db;
  final ProductsDao _productsDao;
  final StockMovementsDao _stockMovementsDao;
  final SyncMetadataService _syncMeta;
  final Clock _clock;
  final IdGenerator _idGenerator;

  StockService(
    this._db,
    this._productsDao,
    this._stockMovementsDao,
    this._syncMeta,
    this._clock,
    this._idGenerator,
  );

  /// [delta] is signed: positive for stock coming in (purchase, return,
  /// initial quantity), negative for stock going out (sale, shrinkage
  /// adjustment). Same check-and-guard shape as PHP's checkout route:
  /// atomically verifies stock_qty + delta >= 0 before committing.
  Future<Result<void>> applyMovement({
    required String productId,
    required String movementType,
    required int delta,
    String? note,
    String? userId,
    // Chemist features: the batch and expiry (YYYY-MM-DD) of stock coming in. Only kept on a movement that adds stock.
    String? batchNumber,
    String? expiryDate,
    DateTime? purchaseDate,
    String? supplier,
    String? invoice,
    int? unitCostCents,
  }) async {
    if (supplier != null && supplier.trim().length > 120 ||
        invoice != null && invoice.trim().length > 80 ||
        unitCostCents != null &&
            (unitCostCents < 0 || unitCostCents > 100000000)) {
      return const Result.failure('Check supplier, invoice, and unit cost.');
    }
    if (purchaseDate == null &&
        (supplier?.trim().isNotEmpty == true ||
            invoice?.trim().isNotEmpty == true ||
            unitCostCents != null)) {
      return const Result.failure('Purchase details require purchased stock.');
    }
    if (purchaseDate != null) {
      if (movementType != 'purchase' || delta <= 0) {
        return const Result.failure(
          'A purchase date needs stock being purchased.',
        );
      }
      final today = _clock.now().toLocal();
      final chosen = DateTime(
        purchaseDate.year,
        purchaseDate.month,
        purchaseDate.day,
      );
      if (chosen.year < 2000 ||
          chosen.isAfter(DateTime(today.year, today.month, today.day))) {
        return const Result.failure('Choose a purchase date up to today.');
      }
    }
    final cleanBatch = batchNumber?.trim();
    final cleanExpiry = expiryDate?.trim();
    if (cleanExpiry != null &&
        cleanExpiry.isNotEmpty &&
        !isExpiryDate(cleanExpiry)) {
      return const Result.failure(
        'Enter the expiry as month and year, MM-YYYY (like 12-2027).',
      );
    }
    if (cleanBatch != null && cleanBatch.length > maxBatchNumberLength) {
      return const Result.failure(
        'A batch number can be at most $maxBatchNumberLength characters.',
      );
    }
    final product = await _productsDao.findById(productId);
    if (product == null) {
      return const Result.failure('Product not found.');
    }

    return _db.transaction(() async {
      final now = _clock.now().toIso8601String();
      final rowsAffected = await _productsDao.applyStockDelta(productId, delta);
      if (rowsAffected == 0) {
        return Result.failure(
          'Only ${product.stockQty} ${product.name} in stock.',
        );
      }

      final rev = await _syncMeta.nextLocalRev();
      final deviceId = await _syncMeta.deviceId();
      await _stockMovementsDao.insertMovement(
        StockMovementsCompanion.insert(
          id: _idGenerator.newId(),
          productId: productId,
          userId: Value(userId),
          movementType: movementType,
          quantity: delta,
          note: Value(
            purchaseDate == null
                ? note
                : stockPurchaseNoteWithDetails(
                    purchaseDate,
                    note,
                    supplier: supplier,
                    invoice: invoice,
                    unitCostCents: unitCostCents,
                  ),
          ),
          batchNumber: Value(
            delta > 0 && cleanBatch != null && cleanBatch.isNotEmpty
                ? cleanBatch
                : null,
          ),
          expiryDate: Value(
            delta > 0 && cleanExpiry != null && cleanExpiry.isNotEmpty
                ? cleanExpiry
                : null,
          ),
          createdAt: now,
          updatedAt: now,
          localRev: rev,
          createdByDeviceId: deviceId,
        ),
      );
      return const Result.ok(null);
    });
  }

  /// Chemist features (2.1.6, owner 2026-12-10: "edit only the expiry date"): gives ALL the stock now on the shelf one
  /// [expiryDate] (YYYY-MM-DD) and [batchNumber], without changing the quantity.
  ///
  /// Sales do not say which batch they took, so a batch's dates cannot simply be edited in place. Instead two
  /// adjustments that cancel out are written, one after the other: -stock carrying the new date (a marker: no other
  /// stock going out ever carries one), then +stock carrying it. The batch list (ExpiryService.batches) counts only
  /// stock received after a product's latest marker, so from now on all of it is this one batch. Both are ordinary
  /// stock movements, so they sync to the other tills like any other; stock_qty is unchanged and still equals the sum.
  Future<Result<int>> redateShelfStock({
    required String productId,
    required String expiryDate,
    String? batchNumber,
    String? userId,
  }) async {
    final cleanExpiry = expiryDate.trim();
    final cleanBatch = batchNumber?.trim();
    if (!isExpiryDate(cleanExpiry)) {
      return const Result.failure(
        'Enter the expiry as month and year, MM-YYYY (like 12-2027).',
      );
    }
    if (cleanBatch != null && cleanBatch.length > maxBatchNumberLength) {
      return const Result.failure(
        'A batch number can be at most $maxBatchNumberLength characters.',
      );
    }
    return _db.transaction(() async {
      final product = await _productsDao.findById(productId);
      if (product == null) return const Result.failure('Product not found.');
      final stock = product.stockQty;
      if (stock <= 0) {
        return const Result.failure(
          'There is no stock to give a date. Add stock with its expiry instead.',
        );
      }
      final deviceId = await _syncMeta.deviceId();
      final at = _clock.now();
      final note =
          'Expiry changed to ${expiryDateLabel(cleanExpiry)} for the $stock in stock';
      final batch = Value(
        cleanBatch != null && cleanBatch.isNotEmpty ? cleanBatch : null,
      );
      for (final (quantity, moment) in [
        (-stock, at),
        (stock, at.add(const Duration(milliseconds: 1))),
      ]) {
        final stamp = moment.toIso8601String();
        await _stockMovementsDao.insertMovement(
          StockMovementsCompanion.insert(
            id: _idGenerator.newId(),
            productId: productId,
            userId: Value(userId),
            movementType: 'adjustment',
            quantity: quantity,
            note: Value(note),
            batchNumber: batch,
            expiryDate: Value(cleanExpiry),
            createdAt: stamp,
            updatedAt: stamp,
            localRev: await _syncMeta.nextLocalRev(),
            createdByDeviceId: deviceId,
          ),
        );
      }
      return Result.ok(stock);
    });
  }
}
