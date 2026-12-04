import 'package:drift/drift.dart';
import 'synced_columns.dart';
import 'users_table.dart';

/// sale_type: 'retail', 'wholesale'.
/// payment_method: 'cash', 'mpesa', 'mpesa_manual', 'paystack' (same 4
/// values as PHP). On the phone, mpesa/mpesa_manual/paystack are marked
/// paid immediately with an optional reference note - there is no online
/// gateway to call while offline, so PHP's pending-status/webhook dance
/// doesn't apply. See PaymentRecords for the note/reference.
/// status: 'paid', 'pending', 'cancelled' (pending is unused in Phase 1
/// since nothing async ever resolves it, but costs nothing to keep for a
/// future "park/hold sale" workflow).
///
/// [saleNumber] is regenerated as deviceShortCode-yyyyMMddHHmmss-
/// randomSuffix in CheckoutService, fixing a genuine collision risk
/// in PHP's `'S' . date('YmdHis')` (one-second resolution, no random
/// suffix) - confirmed at public/index.php:325.
class Sales extends Table with SyncedColumns {
  TextColumn get saleNumber => text()();
  TextColumn get userId => text().references(Users, #id)();
  TextColumn get customerName => text().nullable()();
  TextColumn get customerPhone => text().nullable()();
  TextColumn get saleType => text()();
  TextColumn get paymentMethod => text()();
  IntColumn get subtotalCents => integer()();
  IntColumn get discountCents => integer().withDefault(const Constant(0))();
  IntColumn get totalCents => integer()();
  TextColumn get status => text()();
  // Cash sales only - how much the customer actually handed over, so the
  // receipt can show the change given. Null (not zero) means "not
  // recorded" - a cash sale where the cashier didn't bother entering it
  // (exact change, or just skipped the field), not a real 0 tendered.
  IntColumn get cashReceivedCents => integer().nullable()();

  // Refunds are recorded as their OWN sale row (saleType 'refund') with negative
  // amounts - never as an edit of the original sale. A device only ever pushes the
  // rows it created, so an edit made on another device than the one that rang up the
  // sale would never reach the shop, while a new row always does. A negative sale also
  // makes every older app version's totals come out right without knowing about refunds.
  // [refundOfSaleId] is the sale being refunded and [refundReason] what the person who
  // refunded typed; both are null on every ordinary sale.
  TextColumn get refundOfSaleId => text().nullable()();
  TextColumn get refundReason => text().nullable()();

  // Chemist features: a sale with a prescription-only medicine records the prescription it was sold on (the
  // Prescription register report). Null on every other sale.
  TextColumn get patientName => text().nullable()();
  TextColumn get prescriberName => text().nullable()();
  TextColumn get prescriptionNumber => text().nullable()();
}
