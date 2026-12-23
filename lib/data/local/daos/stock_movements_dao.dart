import 'package:drift/drift.dart';

import '../database.dart';
import '../tables/stock_movements_table.dart';

part 'stock_movements_dao.g.dart';

/// Append-only by construction: only insertMovement() is exposed, no
/// update()/delete() - see stock_movements_table.dart for why this
/// matters for the stock_qty reconciliation invariant.
@DriftAccessor(tables: [StockMovements])
class StockMovementsDao extends DatabaseAccessor<AppDatabase>
    with _$StockMovementsDaoMixin {
  StockMovementsDao(super.db);

  Future<void> insertMovement(StockMovementsCompanion companion) {
    return into(stockMovements).insert(companion);
  }

  Future<List<StockMovement>> forProduct(String productId) {
    return (select(stockMovements)
          ..where((m) => m.productId.equals(productId))
          ..orderBy([(m) => OrderingTerm.desc(m.createdAt)]))
        .get();
  }

  Future<List<StockMovement>> allPurchases() {
    return (select(stockMovements)
          ..where(
            (m) =>
                m.movementType.equals('purchase') &
                m.quantity.isBiggerThanValue(0),
          )
          ..orderBy([(m) => OrderingTerm.desc(m.createdAt)]))
        .get();
  }

  Future<StockMovement?> latestPurchaseForProduct(String productId) {
    return (select(stockMovements)
          ..where(
            (m) =>
                m.productId.equals(productId) &
                m.movementType.equals('purchase') &
                m.note.like('Purchase date: %'),
          )
          ..orderBy([(m) => OrderingTerm.desc(m.createdAt)])
          ..limit(1))
        .getSingleOrNull();
  }
}
