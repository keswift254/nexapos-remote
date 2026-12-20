import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../core/is_web.dart';
import 'database_connection_native.dart'
    if (dart.library.js_interop) 'database_connection_web.dart' as connection;

import 'tables/roles_table.dart';
import 'tables/users_table.dart';
import 'tables/categories_table.dart';
import 'tables/products_table.dart';
import 'tables/sales_table.dart';
import 'tables/sale_items_table.dart';
import 'tables/expenses_table.dart';
import 'tables/stock_movements_table.dart';
import 'tables/payment_records_table.dart';
import 'tables/business_settings_table.dart';
import 'tables/device_meta_table.dart';
import 'daos/users_dao.dart';
import 'daos/categories_dao.dart';
import 'daos/products_dao.dart';
import 'daos/stock_movements_dao.dart';
import 'daos/sales_dao.dart';
import 'daos/sale_items_dao.dart';
import 'daos/payment_records_dao.dart';
import 'daos/business_settings_dao.dart';
import 'daos/reports_dao.dart';
import 'daos/expenses_dao.dart';
import 'sync_metadata.dart';

part 'database.g.dart';

/// While this row is in local_safety_state, the updated_at backstop triggers stay off (see AppDatabase.keepingUpdatedAt).
const _keepUpdatedAtFlag = 'keep_updated_at';

/// While this row is in local_safety_state, rows are being written as another device sent them (see
/// AppDatabase.applyingShopChanges): the revision-owner triggers leave them alone.
const _applyingShopChangesFlag = 'applying_shop_changes';

/// In local_safety_state once a device has nothing left from before the revision-owner triggers to send (see
/// SyncService._sendEditsMadeBeforeRevisionOwners): a new database, a device that joined a shop, or one that sent them.
const editsBeforeRevisionOwnersSentFlag = 'sent_edits_of_other_devices_rows';

/// Tables that use [SyncedColumns] (i.e. everything except [DeviceMeta]).
/// Used to generate the updatedAt backstop triggers below - this list
/// must be kept in sync with the `tables:` list on [AppDatabase] minus
/// DeviceMeta.
const _syncedTableNames = [
  'roles',
  'users',
  'categories',
  'products',
  'sales',
  'sale_items',
  'expenses',
  'stock_movements',
  'payment_records',
  'business_settings',
];

@DriftDatabase(
  tables: [
    Roles,
    Users,
    Categories,
    Products,
    Sales,
    SaleItems,
    Expenses,
    StockMovements,
    PaymentRecords,
    BusinessSettings,
    DeviceMeta,
  ],
  daos: [
    UsersDao,
    CategoriesDao,
    ProductsDao,
    StockMovementsDao,
    SalesDao,
    SaleItemsDao,
    PaymentRecordsDao,
    BusinessSettingsDao,
    ReportsDao,
    ExpensesDao,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  /// See database_connection_native.dart's own doc comment for the full
  /// story - moved out of this file so database.dart itself stays free
  /// of native-only imports (dart:io, path_provider, the FFI sqlite3
  /// package) and can compile for web, which everything that imports
  /// AppDatabase - most of this app's domain/data layer - now also can.
  AppDatabase.defaults() : super(connection.openConnection());

  /// Web-only workaround for a real drift bug, confirmed for real against
  /// this app's own live web deployment: a transaction's COMMIT runs while
  /// drift's internal "in transaction" flag is still set, so the
  /// flush-to-IndexedDB logic that runs after every statement never fires
  /// for the transaction's own writes - they exist only in the page's
  /// memory until something else happens to flush later, and are silently
  /// lost if the page reloads first. Confirmed as the cause of "changes
  /// disappear on refresh, especially on iOS Safari" - fixed upstream
  /// (github.com/simolus3/drift pull #3865) but not yet in a published
  /// drift release as of writing. A harmless statement run immediately
  /// after the transaction has fully closed reliably triggers the flush
  /// that was skipped, at the cost of one extra trivial round trip per
  /// transaction. Native (SQLite via FFI) has no such bug and no IndexedDB
  /// to flush to, so this only runs on web.
  @override
  Future<T> transaction<T>(
    Future<T> Function() action, {
    bool requireNew = false,
  }) async {
    final result = await super.transaction<T>(action, requireNew: requireNew);
    if (isWeb) await customStatement('SELECT 1');
    return result;
  }

  @override
  int get schemaVersion => 10;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          // A browser can close before Drift records user_version. Existing
          // seed rows must survive a retry, and new seed writes are atomic.
          await transaction(() async {
            await m.createAll();
            // The updated_at triggers are made in beforeOpen (on every open, so an existing install gets today's
            // version of them too): they read local_safety_state, which beforeOpen makes first.
            await _seedDeviceMeta();
            await _seedRoles();
            await _seedDefaultBusinessSettings();
          });
        },
        onUpgrade: (m, from, to) async {
          // An upgrade step may add tables and columns, never change existing rows: a row's content, time, change
          // number and device must stay exactly what the shop server and the other devices hold for it
          // (test/data/local/upgrade_keeps_rows_test.dart). A change an update must make to the shop's data is made like
          // any other change - a new revision that syncs.
          if (from < 2) {
            // Sync cursors (Phase 2) - both default to 0, meaning "never
            // pushed/pulled anything yet", correct for an existing
            // installation that predates sync exactly as much as for a
            // brand-new one.
            await _addColumnIfMissing(m, deviceMeta, deviceMeta.lastPushedLocalRev);
            await _addColumnIfMissing(m, deviceMeta, deviceMeta.lastPulledChangeId);
          }
          if (from < 3) {
            // Left as the column default (empty string), not backfilled -
            // see registrationSecret's own doc comment for why that's
            // correct for an existing installation.
            await _addColumnIfMissing(m, deviceMeta, deviceMeta.registrationSecret);
          }
          if (from < 4) {
            // Nullable, no backfill needed - every existing sale simply
            // has no recorded cash-received amount, same as a new cash
            // sale where the cashier skips the field.
            await _addColumnIfMissing(m, sales, sales.cashReceivedCents);
          }
          if (from < 5) {
            // Nullable, no backfill needed - an existing product simply
            // has no barcode recorded until someone scans or types one
            // in, same as a newly added product that skips the field.
            await _addColumnIfMissing(m, products, products.barcode);
          }
          if (from < 6) {
            // Refunds: three nullable columns, nothing to backfill - every existing
            // sale and sale line simply is not a refund.
            await _addColumnIfMissing(m, sales, sales.refundOfSaleId);
            await _addColumnIfMissing(m, sales, sales.refundReason);
            await _addColumnIfMissing(m, saleItems, saleItems.refundOfItemId);
          }
          if (from < 7) {
            // Chemist features (1.0.100): nullable columns only, nothing to backfill - an existing product is not
            // prescription-only and has no packs, existing stock has no batch, no sale has a prescription or a pack, and
            // the shop has the switch off.
            await _addColumnIfMissing(m, products, products.prescriptionOnly);
            await _addColumnIfMissing(m, products, products.packs);
            await _addColumnIfMissing(m, stockMovements, stockMovements.batchNumber);
            await _addColumnIfMissing(m, stockMovements, stockMovements.expiryDate);
            await _addColumnIfMissing(m, sales, sales.patientName);
            await _addColumnIfMissing(m, sales, sales.prescriberName);
            await _addColumnIfMissing(m, sales, sales.prescriptionNumber);
            await _addColumnIfMissing(m, saleItems, saleItems.packName);
            await _addColumnIfMissing(m, saleItems, saleItems.packUnits);
            await _addColumnIfMissing(m, businessSettings, businessSettings.chemistFeatures);
            await _addColumnIfMissing(m, businessSettings, businessSettings.expiryWarningDays);
          }
          if (from < 8) {
            // Retail and wholesale lines in one sale (1.0.101): a nullable column, nothing to backfill - an existing
            // line was sold at its sale's own type.
            await _addColumnIfMissing(m, saleItems, saleItems.priceType);
          }
          if (from < 9) {
            // Receipt details and Chemist pricing (2.1.5): nullable columns, nothing to backfill - an existing shop has
            // no P.O. Box, email or payment details on its receipt, and the default pricing factors.
            await _addColumnIfMissing(m, businessSettings, businessSettings.poBox);
            await _addColumnIfMissing(m, businessSettings, businessSettings.email);
            await _addColumnIfMissing(m, businessSettings, businessSettings.receiptPaymentType);
            await _addColumnIfMissing(m, businessSettings, businessSettings.receiptPaymentNumber);
            await _addColumnIfMissing(m, businessSettings, businessSettings.receiptPaymentAccount);
            await _addColumnIfMissing(m, businessSettings, businessSettings.autoPrices);
            await _addColumnIfMissing(m, businessSettings, businessSettings.costFactor);
            await _addColumnIfMissing(m, businessSettings, businessSettings.wholesaleFactor);
          }
          if (from < 10) {
            // Shop sections (2.1.16): nullable columns, nothing to backfill - no category is in a section yet, every
            // existing expense is the whole shop's, and the switch is off.
            await _addColumnIfMissing(m, categories, categories.section);
            await _addColumnIfMissing(m, expenses, expenses.section);
            await _addColumnIfMissing(m, businessSettings, businessSettings.categorySections);
          }
        },
        beforeOpen: (details) async {
          await customStatement('CREATE TABLE IF NOT EXISTS local_safety_state (id TEXT PRIMARY KEY, value TEXT NOT NULL)');
          // A flag left by a write that never finished must not keep the updated_at backstop off (see keepingUpdatedAt),
          // nor the revision owner (see applyingShopChanges).
          await customStatement(
            "DELETE FROM local_safety_state WHERE id IN ('$_keepUpdatedAtFlag', '$_applyingShopChangesFlag')",
          );
          await _createUpdatedAtTriggers();
          await _createRevisionOwnerTriggers();
          if (details.wasCreated) {
            // Made with the revision-owner triggers in place: no change of this device can be under another's name.
            await customStatement(
              "INSERT OR IGNORE INTO local_safety_state(id, value) VALUES('$editsBeforeRevisionOwnersSentFlag', 'new')",
            );
          }
          for (final table in allTables.where((t) => t.actualTableName != 'device_meta')) {
            for (final operation in ['INSERT', 'UPDATE', 'DELETE']) {
              await customStatement('''CREATE TRIGGER IF NOT EXISTS safety_${table.actualTableName}_$operation
                BEFORE $operation ON "${table.actualTableName}"
                WHEN EXISTS(SELECT 1 FROM local_safety_state WHERE id='shop_change')
                BEGIN SELECT RAISE(ABORT, 'Resolve the shop change before editing data'); END''');
            }
          }
          // The LAN sync asks "what is the newest revision each device made" and
          // "what came after revision N from device X" of every synced table,
          // both after every write and on every pull. With no index on those
          // columns each such question reads the whole table - fine for a small
          // shop, seconds for one with a few years of sales. Idempotent.
          for (final table in allTables) {
            final columns = table.$columns.map((c) => c.$name).toSet();
            if (columns.contains('created_by_device_id') && columns.contains('local_rev')) {
              final name = table.actualTableName;
              await customStatement(
                'CREATE INDEX IF NOT EXISTS idx_${name}_source_rev ON "$name"(created_by_device_id, local_rev)',
              );
            }
          }
          // WAL mode so report/list screens can keep reading while a
          // checkout transaction commits - native only. WAL needs
          // shared-memory-backed locking (a `-shm` file alongside the
          // main db) that browser storage backends (IndexedDB, and
          // OPFS without the exact right setup) don't reliably support;
          // confirmed for real - with this pragma unconditional, opening
          // the same named web database a second time (e.g. a page
          // reload) hung indefinitely waiting on a lock nothing could
          // ever release. Web keeps SQLite's default journal mode
          // instead - less concurrent-read-friendly, but correct, and
          // this app's web sessions aren't juggling the same
          // simultaneous-report-while-checkout-commits load a busy
          // native till is.
          if (!isWeb) {
            await customStatement('PRAGMA journal_mode=WAL');
          }
          await customStatement('PRAGMA foreign_keys=ON');
        },
      );

  /// Runs [body] in one transaction with the updated_at backstop (see
  /// [_createUpdatedAtTriggers]) held off: for writes that change only what this
  /// device keeps for itself - a product's stock count - or a row's change
  /// number, never what the row says. Such a write must not make the row look
  /// newly edited to the shop's other devices or to the server.
  Future<T> keepingUpdatedAt<T>(Future<T> Function() body) => transaction(() async {
        await customStatement(
          "INSERT OR REPLACE INTO local_safety_state(id, value) VALUES('$_keepUpdatedAtFlag', '1')",
        );
        try {
          return await body();
        } finally {
          await customStatement("DELETE FROM local_safety_state WHERE id='$_keepUpdatedAtFlag'");
        }
      });

  /// Runs [body] in one transaction that writes rows exactly as another device sent them (the shop server's changes,
  /// a till's changes over the LAN, the first download of a shop): each row keeps the device and change number it came
  /// with. Every other write is this device's own, and the revision-owner triggers (see [_createRevisionOwnerTriggers])
  /// make the row this device's revision.
  Future<T> applyingShopChanges<T>(Future<T> Function() body) => transaction(() async {
        await customStatement(
          "INSERT OR REPLACE INTO local_safety_state(id, value) VALUES('$_applyingShopChangesFlag', '1')",
        );
        try {
          return await body();
        } finally {
          await customStatement("DELETE FROM local_safety_state WHERE id='$_applyingShopChangesFlag'");
        }
      });

  /// A bare Migrator.addColumn throws "duplicate column name" if the
  /// column is already there, and that is a real state, not a
  /// hypothetical: SQLite records the schema version only after the whole
  /// upgrade finishes, so an upgrade interrupted after the ALTER TABLE
  /// but before that bookkeeping (a browser tab closed or reloaded
  /// during a slow first load, a crash, a killed process) leaves the
  /// column present with the old version number still stored. Every later
  /// open would then re-run the same ALTER and fail forever - reported
  /// for real on the web build as "duplicate column name: barcode",
  /// which locked the device out of the whole app. Checking first makes
  /// each step safe to run again, so an interrupted upgrade just
  /// finishes on the next open.
  Future<void> _addColumnIfMissing(
    Migrator m,
    TableInfo table,
    GeneratedColumn column,
  ) async {
    final columns = await customSelect(
      'PRAGMA table_info("${table.actualTableName}")',
    ).get();
    final exists = columns.any((row) => row.read<String>('name') == column.name);
    if (!exists) await m.addColumn(table, column);
  }

  /// Belt-and-suspenders backstop: every repository method that issues an
  /// UPDATE is required to pass updatedAt explicitly (the real
  /// enforcement point), but if one ever forgets, this trigger stamps it
  /// anyway rather than silently leaving a stale value.
  ///
  /// Padded to 6-digit (microsecond-shaped) fractional seconds, matching
  /// Dart's DateTime.toIso8601String() exactly - SQLite's strftime('%f')
  /// only ever gives 3 digits, and two differently-padded ISO8601
  /// strings can sort incorrectly against each other as plain text
  /// (".123Z" > ".123456Z" lexicographically, backwards from the actual
  /// time order). Dormant today since no call site relies on this
  /// trigger firing, but sync makes updated_at string comparison
  /// cross-device-correctness-load-bearing rather than just a display
  /// value, so it's worth being exactly right now.
  ///
  /// Not for a write made inside [keepingUpdatedAt]: a product's stock count or
  /// a row's change number is not an edit of the row, and stamping it made the
  /// row look newly edited - to the shop's other devices (they keep the newest
  /// copy of a row by updated_at, so a price change made elsewhere could be
  /// dropped as "older") and to the server (a change sent again no longer
  /// matched the copy it holds, and was refused for good). Dropped and made
  /// again on every open, so every install has this version.
  Future<void> _createUpdatedAtTriggers() async {
    for (final table in _syncedTableNames) {
      await customStatement('DROP TRIGGER IF EXISTS trg_${table}_updated_at');
      // Nor when only the device a row belongs to changes (see _createRevisionOwnerTriggers): that is no edit either.
      await customStatement('''
        CREATE TRIGGER trg_${table}_updated_at
        AFTER UPDATE ON $table
        WHEN NEW.updated_at = OLD.updated_at
          AND NEW.created_by_device_id = OLD.created_by_device_id
          AND NOT EXISTS (SELECT 1 FROM local_safety_state WHERE id = '$_keepUpdatedAtFlag')
        BEGIN
          UPDATE $table
          SET updated_at = strftime('%Y-%m-%dT%H:%M:%f', 'now') || '000Z'
          WHERE id = NEW.id;
        END;
      ''');
    }
  }

  /// A change this device makes to a row another device made (a price changed on the PC for an item added on a phone,
  /// a password changed on a phone, an expense removed) takes this device's next change number, so it must also be
  /// this device's revision: created_by_device_id says whose numbering a row's local_rev belongs to, and the upload
  /// sends only this device's revisions. Until 1.0.96 the row kept the other device's name with THIS device's number:
  /// the change never went up, never counted as waiting, and over the LAN it travelled as the other device's revision
  /// under a number that device may have used for something else ("already recorded with different content"; the other
  /// device then skipped its own real revision of that number). Rows written as another device sent them are left
  /// alone (see [applyingShopChanges]). Dropped and made again on every open, so every install has this version.
  Future<void> _createRevisionOwnerTriggers() async {
    for (final table in _syncedTableNames) {
      await customStatement('DROP TRIGGER IF EXISTS trg_${table}_revision_owner');
      await customStatement('''
        CREATE TRIGGER trg_${table}_revision_owner
        AFTER UPDATE OF local_rev ON $table
        WHEN NEW.local_rev <> OLD.local_rev
          AND NEW.created_by_device_id <> (SELECT device_id FROM device_meta LIMIT 1)
          AND NOT EXISTS (SELECT 1 FROM local_safety_state WHERE id = '$_applyingShopChangesFlag')
        BEGIN
          UPDATE $table
          SET created_by_device_id = (SELECT device_id FROM device_meta LIMIT 1)
          WHERE id = NEW.id;
        END;
      ''');
    }
  }

  /// Fixed, hardcoded UUID constants (see [RoleIds]) so role rows line
  /// up by id across every phone and the PC once Phase 2 sync exists.
  ///
  /// Each seed row consumes a real, distinct local_rev via
  /// SyncMetadataService rather than a hardcoded value - a rev shared
  /// across rows would let a later, genuinely different write land on
  /// the exact same rev as a seed row, and a rev-cursor sync can't tell
  /// those two writes apart once that happens.
  Future<void> _seedRoles() async {
    final now = DateTime.now().toUtc().toIso8601String();
    final deviceId = await _currentDeviceId();
    final syncMeta = SyncMetadataService(this);
    final seedRoles = [
      (RoleIds.admin, 'admin', 'Full access'),
      (RoleIds.manager, 'manager', 'Inventory, reports, sales'),
      (RoleIds.cashier, 'cashier', 'Sales terminal only'),
    ];
    for (final (id, name, description) in seedRoles) {
      // Resume an interrupted first open without replacing roles or advancing
      // their sync revisions. Keep the existing device identity and data.
      final existing = await (select(roles)..where((t) => t.id.equals(id)))
          .getSingleOrNull();
      if (existing != null) continue;
      final rev = await syncMeta.nextLocalRev();
      await into(roles).insert(
        RolesCompanion.insert(
          id: id,
          name: name,
          description: Value(description),
          createdAt: now,
          updatedAt: now,
          localRev: rev,
          createdByDeviceId: deviceId,
        ),
        // Another opener can persist this fixed id after the read above.
        // Preserve its row and metadata instead of failing activation.
        mode: InsertMode.insertOrIgnore,
      );
    }
  }

  /// Reads the device id written by [_seedDeviceMeta], which must run
  /// before this is called. Falls back to a throwaway id only as a
  /// defensive guard against call-order mistakes, not a real code path.
  Future<String> _currentDeviceId() async {
    const uuid = Uuid();
    final existing = await (select(deviceMeta)..limit(1)).getSingleOrNull();
    return existing?.deviceId ?? uuid.v4();
  }

  Future<void> _seedDeviceMeta() async {
    const uuid = Uuid();
    final existing = await (select(deviceMeta)..limit(1)).getSingleOrNull();
    if (existing != null) return;
    await into(deviceMeta).insert(
      DeviceMetaCompanion.insert(
        id: 'device',
        deviceId: uuid.v4(),
        deviceLabel: 'This device',
        // v4 again purely because it's already the UUID generator in
        // scope here, not because this needs to look like a device id -
        // any sufficiently random string would do, this just reuses
        // what's already imported. See registrationSecret's doc comment.
        registrationSecret: Value(uuid.v4()),
      ),
    );
  }

  /// Escape hatch for a device whose device_id already has a server-side
  /// registration this app has no way back into - e.g. one that
  /// predates registration_secret_hash existing at all, so there's no
  /// stored secret anywhere to recover against (the ordinary path for
  /// that is register_device's own secret-matched recovery; this is for
  /// when that's genuinely not possible). Generates a fresh
  /// deviceId+registrationSecret pair, same as a brand-new install would
  /// get, so the next registration attempt is a real, unclaimed
  /// device_id instead of colliding with the old one - deliberately
  /// does NOT touch any other table, unlike resetForFreshStart, since
  /// this device's actual business data (products, sales, users,
  /// settings) is real and has nothing to do with the identity problem
  /// being fixed here. Also resets the sync cursors (SyncMetadataService
  /// would otherwise hold onto counters from whatever this device_id
  /// used to be associated with).
  Future<void> regenerateDeviceIdentity() async {
    const uuid = Uuid();
    await (update(deviceMeta)..where((t) => t.id.equals('device'))).write(
      DeviceMetaCompanion(
        deviceId: Value(uuid.v4()),
        registrationSecret: Value(uuid.v4()),
        lastPushedLocalRev: const Value(0),
        lastPulledChangeId: const Value(0),
      ),
    );
  }

  /// Used by "leave shop" - wipes every table's business data, but
  /// deliberately keeps device_meta's identity columns (deviceId,
  /// registrationSecret) untouched: leave_shop on the server moves this
  /// SAME client row to a new, empty shop_id rather than creating a new
  /// device, so the local identity that row is keyed by has to survive
  /// too. roles is untouched too (not shop-specific, nothing to reset).
  /// users ends up empty on purpose - that's what makes
  /// hasAnyUsersProvider correctly re-show the setup wizard, same as a
  /// genuine first run. Sync cursors are the caller's responsibility
  /// (SyncMetadataService.resetCursors, same call join_shop already
  /// makes) - not duplicated here.
  ///
  /// Delete order follows the real FK graph (children before the
  /// parents they reference: payment_records/sale_items/stock_movements
  /// before sales/products, sales/stock_movements/expenses before users,
  /// products before categories) so foreign_keys=ON doesn't reject
  /// anything mid-wipe.
  Future<void> resetForFreshStart() async {
    await transaction(() async {
      await delete(paymentRecords).go();
      await delete(saleItems).go();
      await delete(stockMovements).go();
      await delete(expenses).go();
      await delete(sales).go();
      await delete(products).go();
      await delete(users).go();
      await delete(categories).go();
      await delete(businessSettings).go();
      // Rows set aside by an upload that no longer exist here.
      await customStatement('DROP TABLE IF EXISTS local_sync_quarantine');
      await _seedDefaultBusinessSettings();
    });
  }

  Future<void> _seedDefaultBusinessSettings() async {
    final now = DateTime.now().toUtc().toIso8601String();
    final deviceId = await _currentDeviceId();
    final existing = await (select(businessSettings)..limit(1)).getSingleOrNull();
    if (existing != null) return;
    final rev = await SyncMetadataService(this).nextLocalRev();
    await into(businessSettings).insert(
      BusinessSettingsCompanion.insert(
        id: 'settings',
        businessName: 'My Business',
        createdAt: now,
        updatedAt: now,
        localRev: rev,
        createdByDeviceId: deviceId,
      ),
    );
  }
}
