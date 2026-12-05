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
  return year >= 2000 && year <= 2200 && date.year == year && date.month == month && date.day == day;
}

/// An expiry date as the app shows it and takes it, DD-MM-YYYY ("05-12-2027"), for the stored YYYY-MM-DD. The stored
/// form never changes (it sorts, compares and syncs as it is); anything that is not one comes back as it is.
String expiryDateLabel(String stored) {
  if (!isExpiryDate(stored)) return stored;
  return '${stored.substring(8, 10)}-${stored.substring(5, 7)}-${stored.substring(0, 4)}';
}

/// What is stored (YYYY-MM-DD) for an expiry date typed as DD-MM-YYYY - a one-digit day or month, and / or . between,
/// are taken too. '' for nothing typed. Anything else comes back as typed, so saving it says it is not a real date.
String expiryDateForStorage(String typed) {
  final text = typed.trim();
  final match = RegExp(r'^(\d{1,2})[-/.](\d{1,2})[-/.](\d{4})$').firstMatch(text);
  if (match == null) return text;
  final stored = '${match.group(3)}-${match.group(2)!.padLeft(2, '0')}-${match.group(1)!.padLeft(2, '0')}';
  return isExpiryDate(stored) ? stored : text;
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
  }) async {
    final cleanBatch = batchNumber?.trim();
    final cleanExpiry = expiryDate?.trim();
    if (cleanExpiry != null && cleanExpiry.isNotEmpty && !isExpiryDate(cleanExpiry)) {
      return const Result.failure('Enter the expiry date as a real date, DD-MM-YYYY.');
    }
    if (cleanBatch != null && cleanBatch.length > maxBatchNumberLength) {
      return const Result.failure('A batch number can be at most $maxBatchNumberLength characters.');
    }
    final product = await _productsDao.findById(productId);
    if (product == null) {
      return const Result.failure('Product not found.');
    }

    return _db.transaction(() async {
      final now = _clock.now().toIso8601String();
      final rowsAffected = await _productsDao.applyStockDelta(productId, delta);
      if (rowsAffected == 0) {
        return Result.failure('Only ${product.stockQty} ${product.name} in stock.');
      }

      final rev = await _syncMeta.nextLocalRev();
      final deviceId = await _syncMeta.deviceId();
      await _stockMovementsDao.insertMovement(StockMovementsCompanion.insert(
        id: _idGenerator.newId(),
        productId: productId,
        userId: Value(userId),
        movementType: movementType,
        quantity: delta,
        note: Value(note),
        batchNumber: Value(delta > 0 && cleanBatch != null && cleanBatch.isNotEmpty ? cleanBatch : null),
        expiryDate: Value(delta > 0 && cleanExpiry != null && cleanExpiry.isNotEmpty ? cleanExpiry : null),
        createdAt: now,
        updatedAt: now,
        localRev: rev,
        createdByDeviceId: deviceId,
      ));
      return const Result.ok(null);
    });
  }
}
