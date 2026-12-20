import 'dart:async';
import 'dart:math';

import 'package:intl/intl.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/providers.dart';
import '../../core/result.dart';
import '../../core/utils/clock.dart';
import '../../core/utils/id_generator.dart';
import '../../core/utils/money.dart';
import '../../data/local/database.dart' hide Sale, SaleItem, PaymentRecord, Product;
import '../../data/local/sync_metadata.dart';
import '../../data/repositories/payment_record_repository_impl.dart';
import '../../data/repositories/product_repository_impl.dart';
import '../../data/repositories/sale_item_repository_impl.dart';
import '../../data/repositories/sale_repository_impl.dart';
import '../entities/cart_item.dart';
import '../entities/payment_record.dart';
import '../entities/prescription.dart';
import '../entities/product.dart';
import '../entities/sale.dart';
import '../entities/sale_item.dart';
import '../repositories/payment_record_repository.dart';
import '../repositories/product_repository.dart';
import '../repositories/sale_item_repository.dart';
import '../repositories/sale_repository.dart';
import 'stock_service.dart';
import 'sync_service.dart';
import 'lan_sync_service.dart';

part 'checkout_service.g.dart';

@Riverpod(keepAlive: true)
CheckoutService checkoutService(Ref ref) {
  return CheckoutService(
    ref.watch(appDatabaseProvider),
    ref.watch(saleRepositoryProvider),
    ref.watch(saleItemRepositoryProvider),
    ref.watch(paymentRecordRepositoryProvider),
    ref.watch(productRepositoryProvider),
    ref.watch(stockServiceProvider),
    ref.watch(syncMetadataProvider),
    ref.watch(clockProvider),
    ref.watch(idGeneratorProvider),
    onSaleCommitted: () async {
      await Future.wait([
        ref.read(syncServiceProvider).runSyncCycle(),
        ref.read(lanSyncServiceProvider).syncNow(),
      ]);
    },
  );
}

const paymentMethods = [
  'cash',
  'mpesa',
  'mpesa_manual',
  'paystack',
  'intasend',
];
const saleTypes = ['retail', 'wholesale'];

String? _markedDarajaReceipt(String? receipt) {
  final code = (receipt ?? '').trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
  if (code.isEmpty) return null;
  return 'daraja-receipt:${code.substring(0, code.length > 30 ? 30 : code.length)}';
}

/// The type a sale of [items] is recorded with (1.0.101: each line can be at the retail or the wholesale price, and the
/// line records which - SaleItem.priceType): 'wholesale' when every catalog line is at wholesale, 'retail' when every
/// one is at retail, and the cart's own Retail/Wholesale choice [chosen] for a sale with both (or only manual items).
/// A till that does not know the line prices goes by this.
String recordedSaleType(List<CartItem> items, String chosen) {
  final catalog = [for (final item in items) if (!item.isManual) item];
  if (catalog.isEmpty) return chosen;
  if (catalog.every((item) => item.wholesaleIn(chosen))) return 'wholesale';
  if (catalog.every((item) => !item.wholesaleIn(chosen))) return 'retail';
  return chosen;
}

class CheckoutTotals {
  final Money subtotal;
  final Money discount;
  final Money total;

  const CheckoutTotals({
    required this.subtotal,
    required this.discount,
    required this.total,
  });
}

class _ValidatedCart {
  final List<CartItem> items;
  final Money subtotal;

  /// Chemist features: the name of a prescription-only medicine in the cart when the shop has them on (the sale then
  /// needs a prescription), else null.
  final String? prescriptionOnlyName;

  const _ValidatedCart({required this.items, required this.subtotal, this.prescriptionOnlyName});
}

class _CheckoutAbort implements Exception {
  final String message;
  const _CheckoutAbort(this.message);
}

/// Dart port of PHP's checkout route (public/index.php): same cart
/// validation, same merge-duplicate-product-lines behavior, same
/// stock-guard messages, same subtotal/discount-clamp/total math.
///
/// Two payment lifecycles, matching the plan's "no online gateway
/// while offline" note:
/// - cash/mpesa/mpesa_manual: [checkout] records the sale as 'paid'
///   immediately - there is no confirmation to wait for.
/// - paystack/intasend: a genuinely real gateway round-trip (see
///   PaystackPaymentService/IntaSendPaymentService), so each needs three
///   steps instead of one - [beginPaystackSale]/[beginIntaSendSale]
///   reserves stock and records the sale as 'pending' *after* the
///   gateway has already accepted the charge attempt, then
///   [finalizePaystackSale] or [cancelPaystackSale] (shared by both
///   gateways despite the name) resolves it once the customer has paid
///   or the cashier gives up waiting.
class CheckoutService {
  final AppDatabase _db;
  final SaleRepository _saleRepository;
  final SaleItemRepository _saleItemRepository;
  final PaymentRecordRepository _paymentRecordRepository;
  final ProductRepository _productRepository;
  final StockService _stockService;
  final SyncMetadataService _syncMeta;
  final Clock _clock;
  final IdGenerator _idGenerator;
  final Future<void> Function()? onSaleCommitted;

  CheckoutService(
    this._db,
    this._saleRepository,
    this._saleItemRepository,
    this._paymentRecordRepository,
    this._productRepository,
    this._stockService,
    this._syncMeta,
    this._clock,
    this._idGenerator, {
    this.onSaleCommitted,
  });

  void _triggerImmediateSync() {
    final callback = onSaleCommitted;
    if (callback != null) {
      unawaited(callback().catchError((Object _) {}));
    }
  }

  /// `<device-short-code>-<yyyyMMddHHmmss>-<4-char-random>`, fixing the
  /// collision risk in PHP's `'S' . date('YmdHis')` (one-second
  /// resolution, no random suffix - confirmed at public/index.php:325).
  /// Exposed publicly because PaystackPaymentService needs a sale number
  /// up front, to use as the gateway's transaction reference *before*
  /// the sale row exists.
  Future<String> generateSaleNumber() async {
    final deviceId = await _syncMeta.deviceId();
    final shortCode = deviceId
        .replaceAll('-', '')
        .substring(0, 6)
        .toUpperCase();
    final timestamp = DateFormat('yyyyMMddHHmmss').format(_clock.now());
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    final random = Random.secure();
    final suffix = List.generate(
      4,
      (_) => chars[random.nextInt(chars.length)],
    ).join();
    return '$shortCode-$timestamp-$suffix';
  }

  /// Read-only cart validation + totals, for the cart screen to show a
  /// live running total before the cashier taps checkout.
  ///
  /// [forSale]: also check [prescription] as the sale itself will (Chemist features) - an online payment checks the
  /// cart here before the customer is asked to pay, so a missing prescription stops it before the prompt goes out.
  Future<Result<CheckoutTotals>> previewTotals(
    List<CartItem> cart,
    Money discount, {
    bool forSale = false,
    Prescription? prescription,
  }) async {
    try {
      final validated = await _validateCart(cart);
      if (forSale) _checkedPrescription(validated, prescription);
      return Result.ok(_computeTotals(validated.subtotal, discount));
    } on _CheckoutAbort catch (e) {
      return Result.failure(e.message);
    }
  }

  /// cash/mpesa/mpesa_manual only - paystack and intasend must go
  /// through [beginPaystackSale]/[beginIntaSendSale] since each needs a
  /// real gateway round-trip before anything is written.
  Future<Result<Sale>> checkout({
    required List<CartItem> cart,
    required Money discount,
    String customerName = '',
    String customerPhone = '',
    required String saleType,
    required String paymentMethod,
    String? referenceNote,
    required String userId,
    // Cash - how much the customer handed over, purely so the
    // receipt can show change given. Never validated against total:
    // this is a convenience calculator, not a hard gate that could block
    // a cashier from completing a legitimate sale (a partial/rounded
    // payment, a correction, etc.).
    // M-Pesa Till/Paybill ('mpesa_manual') - the cash part of a SPLIT
    // sale (the cart's "Till/Paybill" for the rest): more than zero and
    // less than the total; the till payment covers the rest (see
    // Sale.isSplitPayment). Ignored for any other method.
    Money? cashReceived,
    // Given only by the M-Pesa Till/Paybill flow (TillSaleService): the shop's server is asked to use the customer's
    // M-Pesa code on THIS sale before it is saved, so the sale's id and number must exist first. Null: made here.
    String? saleId,
    String? saleNumber,
    // Chemist features: the prescription a prescription-only medicine in the cart is sold on (required then, see
    // Prescription). Null for any other sale.
    Prescription? prescription,
  }) async {
    if (!saleTypes.contains(saleType)) {
      return const Result.failure('Select a valid sale type.');
    }
    if (!paymentMethods.contains(paymentMethod) ||
        paymentMethod == 'paystack' ||
        paymentMethod == 'intasend') {
      return const Result.failure('Select a valid payment method.');
    }

    final _ValidatedCart validated;
    final Prescription? recorded;
    try {
      validated = await _validateCart(cart);
      recorded = _checkedPrescription(validated, prescription);
    } on _CheckoutAbort catch (e) {
      return Result.failure(e.message);
    }

    final isExternal =
        paymentMethod == 'mpesa' || paymentMethod == 'mpesa_manual';
    final totals = _computeTotals(validated.subtotal, discount);
    final splitCash = paymentMethod == 'mpesa_manual' ? cashReceived : null;
    if (splitCash != null && (splitCash.cents < 1 || splitCash.cents >= totals.total.cents)) {
      return const Result.failure('The cash part of a split sale must be more than zero and less than the total.');
    }
    final number = saleNumber ?? await generateSaleNumber();
    final id = saleId ?? _idGenerator.newId();
    final trimmedPhone = customerPhone.trim();

    final sale = Sale(
      id: id,
      saleNumber: number,
      userId: userId,
      customerName: customerName.trim().isEmpty
          ? 'Walk-in customer'
          : customerName.trim(),
      customerPhone: isExternal && trimmedPhone.isNotEmpty
          ? trimmedPhone
          : null,
      saleType: recordedSaleType(validated.items, saleType),
      paymentMethod: paymentMethod,
      subtotal: totals.subtotal,
      discount: totals.discount,
      total: totals.total,
      status: 'paid',
      createdAt: _clock.now(),
      cashReceived: paymentMethod == 'cash' ? cashReceived : splitCash,
      patientName: recorded?.patientName,
      prescriberName: recorded?.prescriberName,
      prescriptionNumber: recorded?.prescriptionNumber,
    );

    try {
      await _db.transaction(() async {
        await _saleRepository.create(sale);
        await _insertItemsAndStock(id, number, validated.items, userId, saleType);
        if (isExternal) {
          final trimmedNote = referenceNote?.trim();
          await _paymentRecordRepository.create(
            PaymentRecord(
              id: '',
              saleId: id,
              method: paymentMethod,
              // a split till sale: the till payment covers only what the cash did not
              amount: splitCash == null ? totals.total : totals.total - splitCash,
              referenceNote: (trimmedNote == null || trimmedNote.isEmpty)
                  ? null
                  : trimmedNote,
              status: 'paid',
            ),
          );
        }
      });
    } on _CheckoutAbort catch (e) {
      return Result.failure(e.message);
    }

    _triggerImmediateSync();
    return Result.ok(sale);
  }

  /// Called only after PaystackPaymentService has already created a
  /// real checkout session with Paystack and obtained [paystackReference]
  /// - this method's job is purely to reserve stock and record the sale
  /// as pending, atomically, so no other sale can oversell the same
  /// stock while this customer's payment is in flight.
  Future<Result<Sale>> beginPaystackSale({
    required List<CartItem> cart,
    required Money discount,
    String customerName = '',
    String customerPhone = '',
    required String saleType,
    required String userId,
    required String saleNumber,
    required String paystackReference,
    // Set only for a split cash+M-Pesa sale (cart_screen.dart's "Send
    // M-Pesa prompt for remaining balance") - the cash portion already
    // collected before this gateway call was ever made. Null for a
    // plain Paystack sale.
    Money? cashReceived,
    // Chemist features: the prescription a prescription-only medicine in the cart is sold on (required then, see
    // Prescription). Null for any other sale.
    Prescription? prescription,
  }) async {
    if (!saleTypes.contains(saleType)) {
      return const Result.failure('Select a valid sale type.');
    }

    final _ValidatedCart validated;
    final Prescription? recorded;
    try {
      validated = await _validateCart(cart);
      recorded = _checkedPrescription(validated, prescription);
    } on _CheckoutAbort catch (e) {
      return Result.failure(e.message);
    }

    final totals = _computeTotals(validated.subtotal, discount);
    final saleId = _idGenerator.newId();
    final trimmedPhone = customerPhone.trim();
    final gatewayPortion = cashReceived == null
        ? totals.total
        : totals.total - cashReceived;

    final sale = Sale(
      id: saleId,
      saleNumber: saleNumber,
      userId: userId,
      customerName: customerName.trim().isEmpty
          ? 'Walk-in customer'
          : customerName.trim(),
      customerPhone: trimmedPhone.isEmpty ? null : trimmedPhone,
      saleType: recordedSaleType(validated.items, saleType),
      paymentMethod: 'paystack',
      subtotal: totals.subtotal,
      discount: totals.discount,
      total: totals.total,
      status: 'pending',
      createdAt: _clock.now(),
      cashReceived: cashReceived,
      patientName: recorded?.patientName,
      prescriberName: recorded?.prescriberName,
      prescriptionNumber: recorded?.prescriptionNumber,
    );

    try {
      await _db.transaction(() async {
        await _saleRepository.create(sale);
        await _insertItemsAndStock(saleId, saleNumber, validated.items, userId, saleType);
        await _paymentRecordRepository.create(
          PaymentRecord(
            id: '',
            saleId: saleId,
            method: 'paystack',
            amount: gatewayPortion,
            referenceNote: paystackReference,
            status: 'initiated',
          ),
        );
      });
    } on _CheckoutAbort catch (e) {
      return Result.failure(e.message);
    }

    return Result.ok(sale);
  }

  /// IntaSend's sibling of [beginPaystackSale] - same job (reserve stock,
  /// record the sale as pending, atomically) after IntaSendPaymentService
  /// has already sent the STK push and gotten an invoice id back. Kept as
  /// its own method rather than a generalized "beginGatewaySale(gateway:
  /// ...)" since the two gateways' request/response shapes differ enough
  /// (authorizationUrl vs. nothing to open) that a shared signature would
  /// mostly be optional fields.
  Future<Result<Sale>> beginIntaSendSale({
    required List<CartItem> cart,
    required Money discount,
    String customerName = '',
    required String customerPhone,
    required String saleType,
    required String userId,
    required String saleNumber,
    required String intasendReference,
    // Chemist features: the prescription a prescription-only medicine in the cart is sold on (required then, see
    // Prescription). Null for any other sale.
    Prescription? prescription,
  }) async {
    if (!saleTypes.contains(saleType)) {
      return const Result.failure('Select a valid sale type.');
    }

    final _ValidatedCart validated;
    final Prescription? recorded;
    try {
      validated = await _validateCart(cart);
      recorded = _checkedPrescription(validated, prescription);
    } on _CheckoutAbort catch (e) {
      return Result.failure(e.message);
    }

    final totals = _computeTotals(validated.subtotal, discount);
    final saleId = _idGenerator.newId();
    final trimmedPhone = customerPhone.trim();

    final sale = Sale(
      id: saleId,
      saleNumber: saleNumber,
      userId: userId,
      customerName: customerName.trim().isEmpty
          ? 'Walk-in customer'
          : customerName.trim(),
      customerPhone: trimmedPhone.isEmpty ? null : trimmedPhone,
      saleType: recordedSaleType(validated.items, saleType),
      paymentMethod: 'intasend',
      subtotal: totals.subtotal,
      discount: totals.discount,
      total: totals.total,
      status: 'pending',
      createdAt: _clock.now(),
      patientName: recorded?.patientName,
      prescriberName: recorded?.prescriberName,
      prescriptionNumber: recorded?.prescriptionNumber,
    );

    try {
      await _db.transaction(() async {
        await _saleRepository.create(sale);
        await _insertItemsAndStock(saleId, saleNumber, validated.items, userId, saleType);
        await _paymentRecordRepository.create(
          PaymentRecord(
            id: '',
            saleId: saleId,
            method: 'intasend',
            amount: totals.total,
            referenceNote: intasendReference,
            status: 'initiated',
          ),
        );
      });
    } on _CheckoutAbort catch (e) {
      return Result.failure(e.message);
    }

    return Result.ok(sale);
  }

  /// Idempotent: calling this again on an already-resolved sale is a
  /// no-op that just returns the current row. Shared by every online
  /// gateway (Paystack, IntaSend, ...) despite the name - each one's poll
  /// loop may call this more than once in a race, and none of the actual
  /// logic below is Paystack-specific.
  Future<Result<Sale>> finalizePaystackSale(String saleId, {String? mpesaReceipt}) async {
    final sale = await _saleRepository.findById(saleId);
    if (sale == null) return const Result.failure('Sale not found.');
    if (!sale.isPending) return Result.ok(sale);

    await _db.transaction(() async {
      await _saleRepository.updateStatus(saleId, 'paid');
      final record = await _paymentRecordRepository.forSale(saleId);
      if (record != null) {
        // Keep Safaricom's code distinct from the gateway sale reference, so
        // an ordinary Paystack reference cannot appear as an M-Pesa code.
        await _paymentRecordRepository.updateStatus(
          record.id,
          'paid',
          referenceNote: _markedDarajaReceipt(mpesaReceipt),
        );
      }
    });

    _triggerImmediateSync();
    return Result.ok(sale.copyWith(status: 'paid'));
  }

  /// Adds a code that arrived after the sale was confirmed. A failed or
  /// unrelated transaction cannot change a paid receipt through this path;
  /// the caller must first verify the sale with the shop server.
  Future<bool> saveVerifiedDarajaReceipt(String saleId, String receipt) async {
    final note = _markedDarajaReceipt(receipt);
    if (note == null) return false;
    final sale = await _saleRepository.findById(saleId);
    if (sale == null || !sale.isPaid || sale.paymentMethod != 'paystack') return false;
    final record = await _paymentRecordRepository.forSale(saleId);
    if (record == null || record.status != 'paid' || record.referenceNote?.startsWith('daraja-receipt:') == true) return false;
    await _paymentRecordRepository.updateStatus(record.id, 'paid', referenceNote: note);
    _triggerImmediateSync();
    return true;
  }

  /// Restores the stock [beginPaystackSale]/[beginIntaSendSale] reserved
  /// (as 'return' movements, the same movement-type vocabulary used
  /// everywhere else in this app - see stock_movements_table.dart) and
  /// marks the sale cancelled. Also idempotent, for the same reason as
  /// above, and also shared across every online gateway despite the name.
  Future<Result<void>> cancelPaystackSale(
    String saleId, {
    String reason = 'Online payment not completed',
  }) async {
    final sale = await _saleRepository.findById(saleId);
    if (sale == null) return const Result.failure('Sale not found.');
    if (!sale.isPending) return const Result.ok(null);

    final items = await _saleItemRepository.forSale(saleId);
    await _db.transaction(() async {
      for (final item in items) {
        final productId = item.productId;
        if (productId == null) continue;
        await _stockService.applyMovement(
          productId: productId,
          movementType: 'return',
          // single units: a line of packs gave back quantity x packUnits
          delta: item.units,
          note: reason,
        );
      }
      await _saleRepository.updateStatus(saleId, 'cancelled');
      final record = await _paymentRecordRepository.forSale(saleId);
      if (record != null) {
        await _paymentRecordRepository.updateStatus(record.id, 'failed');
      }
    });

    return const Result.ok(null);
  }

  /// Sales left stranded in 'pending' by the app being killed outright
  /// while PaystackWaitingScreen/IntaSendWaitingScreen was still polling
  /// - returns both gateways' stranded sales together; each service's own
  /// reconcilePendingSales filters to its own paymentMethod before
  /// polling, since a Paystack reference can't be verified against
  /// IntaSend or vice versa.
  Future<List<Sale>> pendingPaystackSales() =>
      _saleRepository.findPendingPaystack();

  /// The gateway reference beginPaystackSale stashed in the payment
  /// record's referenceNote - needed to re-poll a sale found by
  /// [pendingPaystackSales], since PaystackWaitingScreen's own session
  /// object (and the checkout page's authorizationUrl) doesn't survive
  /// an app restart. The underlying lookup is gateway-agnostic (a plain
  /// referenceNote read), so [intasendReferenceFor] is just a same-named
  /// pair for IntaSendPaymentService's call sites rather than separate
  /// logic.
  Future<String?> paystackReferenceFor(String saleId) async {
    final record = await _paymentRecordRepository.forSale(saleId);
    return record?.referenceNote;
  }

  Future<String?> intasendReferenceFor(String saleId) =>
      paystackReferenceFor(saleId);

  /// A recorded sale's lines as cart lines again (name, price, cost and quantity exactly as sold), so a sale whose
  /// payment did not go through can be rung up again without retyping it. Catalog prices for switching retail and
  /// wholesale are not kept on a recorded line, so they come back null here (the cart fills them in again). Each line
  /// stays at the price type it was sold at (a line that does not record one is at the sale's own type).
  Future<List<CartItem>> cartItemsForSale(String saleId) async {
    final items = await _saleItemRepository.forSale(saleId);
    return [
      for (final item in items)
        CartItem(
          productId: item.productId,
          name: item.itemName,
          unitPrice: item.unitPrice,
          costPrice: item.costPrice,
          quantity: item.quantity,
          packName: item.packName,
          packUnits: item.packUnits,
          wholesale: item.priceType == null ? null : item.soldWholesale,
        ),
    ];
  }

  /// Chemist features: the name of a prescription-only medicine in [cart] when the shop has them on - the sale then
  /// needs a prescription (see [Prescription]) - else null. Also null for a cart that cannot be sold as it is (checkout
  /// says why).
  Future<String?> prescriptionOnlyIn(List<CartItem> cart) async {
    try {
      return (await _validateCart(cart)).prescriptionOnlyName;
    } on _CheckoutAbort {
      return null;
    }
  }

  /// The prescription to record on a sale of [cart]: needed when the cart has a prescription-only medicine and the
  /// shop has Chemist features on; recorded whenever one is given (complete, or the sale is refused).
  Prescription? _checkedPrescription(_ValidatedCart cart, Prescription? given) {
    if (given == null || given.isEmpty) {
      final name = cart.prescriptionOnlyName;
      if (name != null) {
        throw _CheckoutAbort(
          '$name is a prescription-only medicine: enter the patient, the prescriber and the prescription number.',
        );
      }
      return null;
    }
    final problem = given.problem;
    if (problem != null) throw _CheckoutAbort(problem);
    return given.trimmed();
  }

  /// Settings > Chemist features, read fresh for each sale (another till may have just turned them on or off).
  Future<bool> _chemistFeaturesOn() async {
    final row = await (_db.select(_db.businessSettings)..limit(1)).getSingleOrNull();
    return row?.chemistFeatures ?? false;
  }

  /// [saleType]: the cart's own Retail/Wholesale choice - the price type of a line that does not say its own.
  Future<void> _insertItemsAndStock(
    String saleId,
    String saleNumber,
    List<CartItem> items,
    String userId,
    String saleType,
  ) async {
    final saleItems = items
        .map(
          (item) => SaleItem(
            id: _idGenerator.newId(),
            saleId: saleId,
            productId: item.productId,
            itemName: item.name,
            quantity: item.quantity,
            unitPrice: item.unitPrice,
            costPrice: item.costPrice,
            lineTotal: item.lineTotal,
            packName: item.packName,
            packUnits: item.packUnits,
            priceType: item.priceTypeIn(saleType),
          ),
        )
        .toList();
    await _saleItemRepository.createMany(saleItems);

    for (final item in items) {
      final productId = item.productId;
      if (productId == null) continue;
      final movement = await _stockService.applyMovement(
        productId: productId,
        movementType: 'sale',
        // single units: a line of packs takes quantity x packUnits off the shelf
        delta: -item.units,
        note: 'Sale $saleNumber',
        userId: userId,
      );
      if (movement.isFailure) {
        movement.when(
          ok: (_) {},
          failure: (message) => throw _CheckoutAbort(message),
        );
      }
    }
  }

  CheckoutTotals _computeTotals(Money subtotal, Money discount) {
    final nonNegativeDiscount = discount.isNegative
        ? const Money.zero()
        : discount;
    final clampedDiscount = nonNegativeDiscount > subtotal
        ? subtotal
        : nonNegativeDiscount;
    final total = subtotal - clampedDiscount;
    return CheckoutTotals(
      subtotal: subtotal,
      discount: clampedDiscount,
      total: total.isNegative ? const Money.zero() : total,
    );
  }

  /// Mirrors PHP's validatedItems loop: manual lines are trusted as
  /// entered (no stock concept), product lines re-fetch the product
  /// fresh (never trusting a stale cart-time snapshot for status/stock),
  /// and multiple cart lines for the same product are merged - summed
  /// quantity, latest-entered price wins, same convention used by the
  /// xlsx importer's duplicate-row merge.
  Future<_ValidatedCart> _validateCart(List<CartItem> cart) async {
    if (cart.isEmpty) {
      throw const _CheckoutAbort('Add at least one product to the sale.');
    }

    final mergedByProduct = <String, CartItem>{};
    final manualItems = <CartItem>[];
    for (final item in cart) {
      if (item.isManual) {
        final name = item.name.trim();
        if (name.isEmpty) {
          throw const _CheckoutAbort('Enter the manual item name.');
        }
        if (item.quantity < 1) {
          throw const _CheckoutAbort(
            'Manual item quantity must be at least 1.',
          );
        }
        if (item.unitPrice.isNegative || item.unitPrice.isZero) {
          throw const _CheckoutAbort(
            'Manual item price must be greater than 0.',
          );
        }
        manualItems.add(item);
        continue;
      }
      final productId = item.productId!;
      if (item.quantity < 1) {
        throw const _CheckoutAbort(
          'Each sale item must have a valid product and quantity.',
        );
      }
      // One line per product sold the same way: single units, or one pack size (Chemist features).
      final key = '$productId\u0000${item.packName ?? ''}';
      final existing = mergedByProduct[key];
      mergedByProduct[key] = existing == null
          ? item
          : existing.copyWith(
              quantity: existing.quantity + item.quantity,
              unitPrice: item.unitPrice,
            );
    }

    final validated = <CartItem>[...manualItems];
    final products = <String, Product>{};
    // Single units each product takes off the shelf, over all its lines (a strip and single tablets of one medicine).
    final unitsWanted = <String, int>{};
    final soldByPack = <String>{};
    String? prescriptionOnlyName;
    bool? chemistOn;
    for (final item in mergedByProduct.values) {
      final productId = item.productId!;
      final product = products[productId] ?? await _productRepository.findById(productId);
      if (product == null || !product.isActive) {
        throw const _CheckoutAbort(
          'One of the selected products is no longer available.',
        );
      }
      products[productId] = product;
      if (product.stockQty < 1) {
        throw _CheckoutAbort('${product.name} is out of stock.');
      }
      var line = item.copyWith(name: product.name, costPrice: product.costPrice);
      if (item.packName != null || item.packUnits != null) {
        // A pack is sold as the product has it now; one changed or taken away since it went into the cart is not sold
        // at the cart's old price.
        final pack = product.packNamed(item.packName);
        if (pack == null || pack.units != item.packUnits) {
          throw _CheckoutAbort(
            '${product.name} is no longer sold by the ${item.packName ?? 'pack'} as it was in this sale. '
            'Take it out of the sale and add it again.',
          );
        }
        // a pack's cost is what its single units cost, so the profit on the line stays right
        line = line.copyWith(packName: pack.name, packUnits: pack.units, costPrice: product.costPrice * pack.units);
        soldByPack.add(productId);
      }
      unitsWanted[productId] = (unitsWanted[productId] ?? 0) + line.units;
      if (product.prescriptionOnly && prescriptionOnlyName == null) {
        chemistOn ??= await _chemistFeaturesOn();
        if (chemistOn) prescriptionOnlyName = product.name;
      }
      validated.add(line);
    }
    for (final entry in unitsWanted.entries) {
      final product = products[entry.key]!;
      if (entry.value > product.stockQty) {
        throw _CheckoutAbort(
          soldByPack.contains(entry.key)
              ? 'Only ${product.stockQty} ${product.name} in stock - this sale needs ${entry.value} '
                  '(a pack counts as its single units).'
              : 'Only ${product.stockQty} ${product.name} in stock.',
        );
      }
    }

    final subtotal = validated.fold(
      const Money.zero(),
      (sum, item) => sum + item.lineTotal,
    );
    return _ValidatedCart(items: validated, subtotal: subtotal, prescriptionOnlyName: prescriptionOnlyName);
  }
}
