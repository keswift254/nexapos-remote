import 'package:drift/drift.dart';
import '../local/database.dart';

/// One entry per table in the sync engine's generic push/pull loop -
/// deliberately NOT per-table mapping logic (Drift's own generated
/// toJson()/fromJson()/toCompanion() already does that, confirmed
/// present for every synced table's row class), just the small amount
/// of per-table glue Dart's type system can't unify away: which
/// concrete Drift table/row/companion this is, whether it's append-only
/// (no update path exists at all, so applying an incoming row is just
/// insert-or-ignore, no last-write-wins compare needed), and - for
/// products only - which columns must never be overwritten by a pull.
class SyncTableAdapter {
  final String tableName;
  final bool isAppendOnly;

  /// Rows this device authored (createdByDeviceId = this device) with
  /// local_rev > sinceRev, as plain JSON maps ready to push.
  final Future<List<Map<String, dynamic>>> Function(AppDatabase db, String deviceId, int sinceRev) pendingRowsJson;

  /// LWW tables only: the local row's (updatedAt, createdByDeviceId) for
  /// the given id, or null if no local copy exists yet. Used by
  /// SyncService to decide whether an incoming change should win before
  /// ever calling [applyPayload].
  final Future<({String updatedAt, String deviceId})?> Function(AppDatabase db, String id)? findLocalMeta;

  /// Writes an incoming payload as the new local truth for its row -
  /// insert if missing, overwrite if present. For products, silently
  /// leaves stockQty/imagePath untouched via Value.absent() (Drift skips
  /// absent fields on update, and uses the column's own default -
  /// 0 for stockQty, null for imagePath - on insert), never the
  /// incoming value.
  final Future<void> Function(AppDatabase db, Map<String, dynamic> payload) applyPayload;

  const SyncTableAdapter({
    required this.tableName,
    required this.isAppendOnly,
    required this.pendingRowsJson,
    this.findLocalMeta,
    required this.applyPayload,
  });
}

/// Chemist features (1.0.100): a till running an older version does not know these fields, so a row it changed reaches
/// this device without them (over the LAN, or from a shop server that has not filled them in). A field that is ABSENT
/// from a pulled payload therefore leaves the local value as it is - only a payload that carries the field changes it.
/// Without this, editing a product's price on an older till would clear its packs and its prescription-only mark on
/// every updated till. The shop server does the same for what it stores (push_changes carries them forward).
///
/// And the other way: NULL in one of these columns means "not known" (a row made before the feature, or one this till
/// pulled while it ran an older version, which dropped the fields), so this till leaves a NULL field OUT of what it
/// sends rather than sending it empty over the shop's real value. A value that was taken away is stored as one (false,
/// "[]") and is sent. Ordinary records therefore look exactly as before the feature.
///
/// sale_items.priceType (1.0.101: a sale's lines can be retail or wholesale) is not a Chemist feature, but older tills
/// do not know it either, so it follows exactly the same rules.
const chemistPayloadKeys = <String, List<String>>{
  'products': ['prescriptionOnly', 'packs'],
  'sales': ['patientName', 'prescriberName', 'prescriptionNumber'],
  'sale_items': ['packName', 'packUnits', 'priceType'],
  'stock_movements': ['batchNumber', 'expiryDate'],
  // 2.1.5: the receipt's P.O. Box, email and payment details, and the Chemist pricing settings - older tills do not know
  // them either.
  'business_settings': [
    'chemistFeatures',
    'expiryWarningDays',
    'poBox',
    'email',
    'receiptPaymentType',
    'receiptPaymentNumber',
    'receiptPaymentAccount',
    'autoPrices',
    'costFactor',
    'wholesaleFactor',
    // 2.1.16: the Shop sections switch
    'categorySections',
  ],
  // 2.1.16, Shop sections: the section a category is in and the one an expense is for - older tills do not know them.
  'categories': ['section'],
  'expenses': ['section'],
};

/// [json] (a row of [table] as this till sends it) without the chemist fields it does not know.
Map<String, dynamic> withoutUnknownChemistFields(String table, Map<String, dynamic> json) {
  for (final key in chemistPayloadKeys[table] ?? const <String>[]) {
    if (json.containsKey(key) && json[key] == null) json.remove(key);
  }
  return json;
}

/// [value] when [json] carries [key], otherwise "leave it as it is".
Value<T> _ifSent<T>(Map<String, dynamic> json, String key, Value<T> value) =>
    json.containsKey(key) ? value : Value<T>.absent();

Future<List<Map<String, dynamic>>> _pending<Row>(
  Selectable<Row> query,
  Map<String, dynamic> Function(Row) toJson,
) async {
  final rows = await query.get();
  return rows.map(toJson).toList();
}

final Map<String, SyncTableAdapter> syncTableAdapters = {
  'roles': SyncTableAdapter(
    tableName: 'roles',
    isAppendOnly: false,
    pendingRowsJson: (db, deviceId, sinceRev) => _pending(
      db.select(db.roles)..where((t) => t.createdByDeviceId.equals(deviceId) & t.localRev.isBiggerThanValue(sinceRev)),
      (row) => row.toJson(),
    ),
    findLocalMeta: (db, id) async {
      final row = await (db.select(db.roles)..where((t) => t.id.equals(id))).getSingleOrNull();
      return row == null ? null : (updatedAt: row.updatedAt, deviceId: row.createdByDeviceId);
    },
    applyPayload: (db, json) => db.into(db.roles).insertOnConflictUpdate(Role.fromJson(json).toCompanion(false)),
  ),
  'users': SyncTableAdapter(
    tableName: 'users',
    isAppendOnly: false,
    pendingRowsJson: (db, deviceId, sinceRev) => _pending(
      db.select(db.users)..where((t) => t.createdByDeviceId.equals(deviceId) & t.localRev.isBiggerThanValue(sinceRev)),
      (row) => row.toJson(),
    ),
    findLocalMeta: (db, id) async {
      final row = await (db.select(db.users)..where((t) => t.id.equals(id))).getSingleOrNull();
      return row == null ? null : (updatedAt: row.updatedAt, deviceId: row.createdByDeviceId);
    },
    applyPayload: (db, json) => db.into(db.users).insertOnConflictUpdate(User.fromJson(json).toCompanion(false)),
  ),
  'categories': SyncTableAdapter(
    tableName: 'categories',
    isAppendOnly: false,
    pendingRowsJson: (db, deviceId, sinceRev) => _pending(
      db.select(db.categories)..where((t) => t.createdByDeviceId.equals(deviceId) & t.localRev.isBiggerThanValue(sinceRev)),
      (row) => withoutUnknownChemistFields('categories', row.toJson()),
    ),
    findLocalMeta: (db, id) async {
      final row = await (db.select(db.categories)..where((t) => t.id.equals(id))).getSingleOrNull();
      return row == null ? null : (updatedAt: row.updatedAt, deviceId: row.createdByDeviceId);
    },
    applyPayload: (db, json) {
      final row = Category.fromJson(json).toCompanion(false);
      return db.into(db.categories).insertOnConflictUpdate(row.copyWith(section: _ifSent(json, 'section', row.section)));
    },
  ),
  'products': SyncTableAdapter(
    tableName: 'products',
    isAppendOnly: false,
    pendingRowsJson: (db, deviceId, sinceRev) => _pending(
      db.select(db.products)..where((t) => t.createdByDeviceId.equals(deviceId) & t.localRev.isBiggerThanValue(sinceRev)),
      (row) => withoutUnknownChemistFields('products', row.toJson()),
    ),
    findLocalMeta: (db, id) async {
      final row = await (db.select(db.products)..where((t) => t.id.equals(id))).getSingleOrNull();
      return row == null ? null : (updatedAt: row.updatedAt, deviceId: row.createdByDeviceId);
    },
    applyPayload: (db, json) {
      final row = Product.fromJson(json).toCompanion(false);
      return db.into(db.products).insertOnConflictUpdate(
            row.copyWith(
              stockQty: const Value.absent(),
              imagePath: const Value.absent(),
              prescriptionOnly: _ifSent(json, 'prescriptionOnly', row.prescriptionOnly),
              packs: _ifSent(json, 'packs', row.packs),
            ),
          );
    },
  ),
  'sales': SyncTableAdapter(
    tableName: 'sales',
    isAppendOnly: false,
    pendingRowsJson: (db, deviceId, sinceRev) => _pending(
      db.select(db.sales)..where((t) => t.createdByDeviceId.equals(deviceId) & t.localRev.isBiggerThanValue(sinceRev)),
      (row) => withoutUnknownChemistFields('sales', row.toJson()),
    ),
    findLocalMeta: (db, id) async {
      final row = await (db.select(db.sales)..where((t) => t.id.equals(id))).getSingleOrNull();
      return row == null ? null : (updatedAt: row.updatedAt, deviceId: row.createdByDeviceId);
    },
    applyPayload: (db, json) {
      final row = Sale.fromJson(json).toCompanion(false);
      return db.into(db.sales).insertOnConflictUpdate(
            row.copyWith(
              patientName: _ifSent(json, 'patientName', row.patientName),
              prescriberName: _ifSent(json, 'prescriberName', row.prescriberName),
              prescriptionNumber: _ifSent(json, 'prescriptionNumber', row.prescriptionNumber),
            ),
          );
    },
  ),
  // sale_items: no update path exists anywhere (immutable by design,
  // per sale_item_repository.dart) - applying an incoming row is purely
  // insert-or-ignore, never a LWW compare.
  'sale_items': SyncTableAdapter(
    tableName: 'sale_items',
    isAppendOnly: true,
    pendingRowsJson: (db, deviceId, sinceRev) => _pending(
      db.select(db.saleItems)..where((t) => t.createdByDeviceId.equals(deviceId) & t.localRev.isBiggerThanValue(sinceRev)),
      (row) => withoutUnknownChemistFields('sale_items', row.toJson()),
    ),
    applyPayload: (db, json) => db.into(db.saleItems).insert(
          SaleItem.fromJson(json).toCompanion(false),
          mode: InsertMode.insertOrIgnore,
        ),
  ),
  'expenses': SyncTableAdapter(
    tableName: 'expenses',
    isAppendOnly: false,
    pendingRowsJson: (db, deviceId, sinceRev) => _pending(
      db.select(db.expenses)..where((t) => t.createdByDeviceId.equals(deviceId) & t.localRev.isBiggerThanValue(sinceRev)),
      (row) => withoutUnknownChemistFields('expenses', row.toJson()),
    ),
    findLocalMeta: (db, id) async {
      final row = await (db.select(db.expenses)..where((t) => t.id.equals(id))).getSingleOrNull();
      return row == null ? null : (updatedAt: row.updatedAt, deviceId: row.createdByDeviceId);
    },
    applyPayload: (db, json) {
      final row = Expense.fromJson(json).toCompanion(false);
      return db.into(db.expenses).insertOnConflictUpdate(row.copyWith(section: _ifSent(json, 'section', row.section)));
    },
  ),
  // stock_movements: append-only by construction (StockMovementsDao
  // exposes insert only) - see stock_movements_table.dart. products
  // stock_qty is deliberately recomputed from this table after a pull,
  // never synced as a plain field - see SyncService.
  'stock_movements': SyncTableAdapter(
    tableName: 'stock_movements',
    isAppendOnly: true,
    pendingRowsJson: (db, deviceId, sinceRev) => _pending(
      db.select(db.stockMovements)..where((t) => t.createdByDeviceId.equals(deviceId) & t.localRev.isBiggerThanValue(sinceRev)),
      (row) => withoutUnknownChemistFields('stock_movements', row.toJson()),
    ),
    applyPayload: (db, json) => db.into(db.stockMovements).insert(
          StockMovement.fromJson(json).toCompanion(false),
          mode: InsertMode.insertOrIgnore,
        ),
  ),
  'payment_records': SyncTableAdapter(
    tableName: 'payment_records',
    isAppendOnly: false,
    pendingRowsJson: (db, deviceId, sinceRev) => _pending(
      db.select(db.paymentRecords)..where((t) => t.createdByDeviceId.equals(deviceId) & t.localRev.isBiggerThanValue(sinceRev)),
      (row) => row.toJson(),
    ),
    findLocalMeta: (db, id) async {
      final row = await (db.select(db.paymentRecords)..where((t) => t.id.equals(id))).getSingleOrNull();
      return row == null ? null : (updatedAt: row.updatedAt, deviceId: row.createdByDeviceId);
    },
    applyPayload: (db, json) =>
        db.into(db.paymentRecords).insertOnConflictUpdate(PaymentRecord.fromJson(json).toCompanion(false)),
  ),
  'business_settings': SyncTableAdapter(
    tableName: 'business_settings',
    isAppendOnly: false,
    pendingRowsJson: (db, deviceId, sinceRev) => _pending(
      db.select(db.businessSettings)..where((t) => t.createdByDeviceId.equals(deviceId) & t.localRev.isBiggerThanValue(sinceRev)),
      (row) => withoutUnknownChemistFields('business_settings', row.toJson()),
    ),
    findLocalMeta: (db, id) async {
      final row = await (db.select(db.businessSettings)..where((t) => t.id.equals(id))).getSingleOrNull();
      return row == null ? null : (updatedAt: row.updatedAt, deviceId: row.createdByDeviceId);
    },
    applyPayload: (db, json) {
      final row = BusinessSetting.fromJson(json).toCompanion(false);
      return db.into(db.businessSettings).insertOnConflictUpdate(
            row.copyWith(
              chemistFeatures: _ifSent(json, 'chemistFeatures', row.chemistFeatures),
              expiryWarningDays: _ifSent(json, 'expiryWarningDays', row.expiryWarningDays),
              poBox: _ifSent(json, 'poBox', row.poBox),
              email: _ifSent(json, 'email', row.email),
              receiptPaymentType: _ifSent(json, 'receiptPaymentType', row.receiptPaymentType),
              receiptPaymentNumber: _ifSent(json, 'receiptPaymentNumber', row.receiptPaymentNumber),
              receiptPaymentAccount: _ifSent(json, 'receiptPaymentAccount', row.receiptPaymentAccount),
              autoPrices: _ifSent(json, 'autoPrices', row.autoPrices),
              costFactor: _ifSent(json, 'costFactor', row.costFactor),
              wholesaleFactor: _ifSent(json, 'wholesaleFactor', row.wholesaleFactor),
              categorySections: _ifSent(json, 'categorySections', row.categorySections),
            ),
          );
    },
  ),
};
