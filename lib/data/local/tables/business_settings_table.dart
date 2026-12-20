import 'package:drift/drift.dart';
import 'synced_columns.dart';

/// Single-row table. PHP's equivalent (config/config.php's 'receipt'
/// section: business_name, address, phone, footer, paper_width_mm,
/// currency) is file-based - a phone has no config file to hand-edit, so
/// this must be DB-backed and editable from a Settings screen from day
/// one. Uses the full sync mixin (unlike DeviceMeta) because business
/// settings are genuinely synchronizable data: if the PHP side ever
/// moves its own config into a DB table (a noted Phase 2 possibility),
/// this becomes its natural sync counterpart.
class BusinessSettings extends Table with SyncedColumns {
  TextColumn get businessName => text()();
  TextColumn get address => text().nullable()();
  TextColumn get phone => text().nullable()();
  TextColumn get receiptFooter => text().nullable()();
  TextColumn get currency => text().withDefault(const Constant('KES'))();
  IntColumn get paperWidthMm => integer().withDefault(const Constant(58))();

  // Chemist features switch (Settings > Chemist features), shop-wide; null = off. expiryWarningDays: how far ahead the
  // "Expiring soon" list looks (null = 90).
  BoolColumn get chemistFeatures => boolean().nullable()();
  IntColumn get expiryWarningDays => integer().nullable()();

  // 2.1.5, all nullable (null = not set; a detail that was taken away is stored as '' so the removal syncs - see
  // chemistPayloadKeys). The receipt's P.O. Box and email, and where a customer can pay the shop: the kind
  // ('paybill', 'buy_goods' or 'pochi'), its number, and the account number (Paybill only).
  TextColumn get poBox => text().nullable()();
  TextColumn get email => text().nullable()();
  TextColumn get receiptPaymentType => text().nullable()();
  TextColumn get receiptPaymentNumber => text().nullable()();
  TextColumn get receiptPaymentAccount => text().nullable()();
  // Chemist features: the product form fills the cost and the wholesale price in from the retail price (null = on);
  // cost = retail x costFactor, wholesale = cost x wholesaleFactor rounded to the nearest 5. Both factors are stored
  // in ten-thousandths (7500 = 0.75, 11110 = 1.111; null = those).
  BoolColumn get autoPrices => boolean().nullable()();
  IntColumn get costFactor => integer().nullable()();
  IntColumn get wholesaleFactor => integer().nullable()();

  // 2.1.16: Shop sections (Settings > Shop sections) - categories are put in Pharmacy, Cosmetics or General store and
  // Reports can show one section. Null = off.
  BoolColumn get categorySections => boolean().nullable()();
}
