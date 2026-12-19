import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../../core/providers.dart';
import '../../core/utils/money.dart';
import '../../domain/entities/cart_item.dart';
import '../../domain/entities/product.dart';
import 'cart_state.dart';

part 'cart_notifier.g.dart';

/// The one row this key ever occupies in local_safety_state (see
/// database.dart's own use of that table for sync/shop-change markers)
/// - a device-local draft of whatever's in the cart, never synced to
/// other devices, so a half-finished sale survives the app being
/// closed, the device restarting, or an update being installed over
/// it, exactly like the rest of the shop's data already does by living
/// in the same SQLite file.
const _cartDraftKey = 'cart_draft';

@Riverpod(keepAlive: true)
class CartNotifier extends _$CartNotifier {
  @override
  CartState build() {
    // listenSelf calls its listener once immediately after build()
    // completes, with previous == null (see its own doc comment) - not
    // just on later changes, as its name might suggest. Persisting on
    // that first call would immediately overwrite local_safety_state
    // with this fresh, still-empty initial CartState() the moment
    // ANYTHING first reads cartProvider, wiping out a real draft before
    // restore() (called separately, see below) ever gets a chance to
    // read it back - confirmed for real via a failing "survives an app
    // restart" test before this guard was added. Only a genuine
    // subsequent state change (previous != null) is worth writing.
    listenSelf((previous, next) {
      if (previous != null) _persist(next);
    });
    return const CartState();
  }

  /// Called once from app.dart's real startup sequence (alongside
  /// pendingPaystackSalesProvider.reconcile() and the rest) - not from
  /// build() itself, since almost every feature widget test constructs
  /// a bare CartScreen/DashboardScreen without ever mounting the real
  /// app root that would call this. Reading the database eagerly and
  /// unconditionally inside build() used to fire the instant anything
  /// first watched this provider, including in those tests, which don't
  /// override appDatabaseProvider and have no reason to - the resulting
  /// real (non-memory) connection's own background timers routinely
  /// outlived a test's handful of pump() calls, failing it with "A
  /// Timer is still pending even after the widget tree was disposed."
  Future<void> restore() async {
    final db = ref.read(appDatabaseProvider);
    final row = await db
        .customSelect(
          "SELECT value FROM local_safety_state WHERE id='$_cartDraftKey'",
        )
        .getSingleOrNull();
    if (row == null) return;
    try {
      final restored = cartStateFromJson(
        jsonDecode(row.data['value'] as String) as Map<String, dynamic>,
      );
      if (restored.isNotEmpty) state = await _withCatalogPrices(restored);
    } catch (_) {
      // A draft from an older, incompatible app version, or genuinely
      // corrupt - dropping it silently is safer than crashing the cart
      // on every future launch.
    }
  }

  /// A draft saved by an older version has no catalog prices on its lines, so
  /// switching it to wholesale could not re-price them. Fill them in from the
  /// products as they are now (the lines keep the price they were added at until
  /// the sale type is switched). Best effort: a product that is gone, or a
  /// database that cannot be read, just leaves that line as it was.
  Future<CartState> _withCatalogPrices(CartState draft) async {
    final missing = [
      for (final item in draft.items)
        // (a line of packs always has its pack's prices: the product's are per single unit)
        if (!item.isManual && item.packName == null && (item.retailPrice == null || item.wholesalePrice == null))
          item.productId!,
    ];
    if (missing.isEmpty) return draft;
    try {
      final rows = await ref
          .read(appDatabaseProvider)
          .customSelect(
            'SELECT id, retail_price_cents, wholesale_price_cents FROM products '
            'WHERE id IN (${List.filled(missing.length, '?').join(',')})',
            variables: [for (final id in missing) Variable.withString(id)],
          )
          .get();
      final prices = {
        for (final row in rows)
          row.data['id'] as String: (
            Money(row.data['retail_price_cents'] as int),
            Money(row.data['wholesale_price_cents'] as int),
          ),
      };
      return draft.copyWith(
        items: [
          for (final item in draft.items)
            if (!item.isManual && item.packName == null && prices.containsKey(item.productId))
              item.copyWith(
                retailPrice: item.retailPrice ?? prices[item.productId]!.$1,
                wholesalePrice: item.wholesalePrice ?? prices[item.productId]!.$2,
              )
            else
              item,
        ],
      );
    } catch (_) {
      return draft;
    }
  }

  Future<void> _persist(CartState draft) async {
    final db = ref.read(appDatabaseProvider);
    if (draft.isEmpty) {
      await db.customStatement(
        "DELETE FROM local_safety_state WHERE id='$_cartDraftKey'",
      );
      return;
    }
    await db.customStatement(
      "INSERT OR REPLACE INTO local_safety_state(id,value) VALUES('$_cartDraftKey',?)",
      [jsonEncode(cartStateToJson(draft))],
    );
  }

  /// Adding the same product twice increments its existing line rather
  /// than creating a second one, so the cart screen never shows a
  /// product listed twice - CheckoutService also defensively merges
  /// duplicate lines, but the cart UI shouldn't rely on that.
  ///
  /// [pack] (Chemist features): sold by that pack instead of by the single unit - its own line, at the pack's price
  /// (a strip and single tablets of one medicine are two lines).
  ///
  /// A new line is at the price of the cart's Retail/Wholesale choice; adding more of a line already in the cart keeps
  /// that line's own price (it may have been switched on its own).
  void addProduct(Product product, {ProductPack? pack}) {
    final wholesale = state.saleType == 'wholesale';
    final item = pack == null
        ? CartItem(
            productId: product.id,
            name: product.name,
            unitPrice: product.priceFor(state.saleType),
            costPrice: product.costPrice,
            quantity: 1,
            retailPrice: product.retailPrice,
            wholesalePrice: product.wholesalePrice,
            wholesale: wholesale,
          )
        : CartItem(
            productId: product.id,
            name: product.name,
            unitPrice: pack.priceFor(state.saleType),
            costPrice: product.costPrice * pack.units,
            quantity: 1,
            retailPrice: pack.retailPrice,
            wholesalePrice: pack.wholesalePrice,
            packName: pack.name,
            packUnits: pack.units,
            wholesale: wholesale,
          );
    final index = state.items.indexWhere((line) => line.sameLineAs(item));
    if (index >= 0) {
      updateQuantity(index, state.items[index].quantity + 1);
      return;
    }
    state = state.copyWith(items: [...state.items, item]);
  }

  void addManualItem({required String name, required int quantity, required Money price}) {
    final item = CartItem(name: name, unitPrice: price, costPrice: const Money.zero(), quantity: quantity);
    state = state.copyWith(items: [...state.items, item]);
  }

  void updateQuantity(int index, int quantity) {
    if (quantity < 1) {
      removeAt(index);
      return;
    }
    final items = [...state.items];
    items[index] = items[index].copyWith(quantity: quantity);
    state = state.copyWith(items: items);
  }

  void removeAt(int index) {
    final items = [...state.items]..removeAt(index);
    state = state.copyWith(items: items);
  }

  /// Switching between retail and wholesale re-prices every catalog line already
  /// in the cart, not just the ones added afterwards (manual items keep the price
  /// they were typed with).
  void setSaleType(String saleType) => state = state.copyWith(
    saleType: saleType,
    items: [for (final item in state.items) item.repricedFor(saleType)],
  );

  /// One line at the wholesale price ([wholesale] true) or the retail price, the rest of the cart as it is - a sale can
  /// mix them (1.0.101). The sale's Retail/Wholesale choice stays what new lines get.
  void setLineWholesale(int index, bool wholesale) {
    if (index < 0 || index >= state.items.length) return;
    final items = [...state.items];
    items[index] = items[index].atWholesale(wholesale);
    state = state.copyWith(items: items);
  }

  /// A discount typed in (an amount) - also ends a percent discount.
  void setDiscount(Money discount) => state = state.copyWith(discount: discount, discountPercent: 0);

  /// Chemist features: a discount of [percent] of the subtotal, following the cart (0 = none: back to typing one in).
  void setDiscountPercent(int percent) =>
      state = state.copyWith(discount: const Money.zero(), discountPercent: percent.clamp(0, 100));

  void setPaymentMethod(String method) {
    // 'intasend' and 'mpesa' are retired - no cashier can select them anymore (cart_screen.dart's picker no longer offers
    // them), so a new cart is never settable to them either. Already recorded/still-pending sales are untouched by this -
    // this only governs new cart state, never historical data. 'mpesa_manual' is back as "M-Pesa Till/Paybill": the
    // customer paid the shop's own till or paybill, and the code is checked with the shop's server (TillSaleService).
    if (method != 'cash' && method != 'paystack' && method != 'mpesa_manual') return;
    state = state.copyWith(paymentMethod: method);
  }

  void setReferenceNote(String note) => state = state.copyWith(referenceNote: note);

  void setCashReceived(Money amount) => state = state.copyWith(cashReceived: amount);

  /// The customer's M-Pesa number for an M-Pesa prompt.
  void setCustomerPhone(String phone) => state = state.copyWith(customerPhone: phone);

  void clear() => state = const CartState();

  /// Replaces the whole cart, as when a held sale is opened again. Lines saved by an older
  /// version get their catalog prices filled in, same as a restored draft.
  Future<void> replaceWith(CartState next) async {
    state = await _withCatalogPrices(next);
  }
}

/// Hand-written rather than json_serializable-generated: CartState only
/// ever needs to round-trip through this one local draft slot, so a
/// generated file (and wiring CartItem/Money into it too) would be a
/// lot of build_runner output for two small, stable shapes.
Map<String, dynamic> cartStateToJson(CartState state) => {
  'items': state.items.map(cartItemToJson).toList(),
  'saleType': state.saleType,
  'discount': state.discount.cents,
  'customerName': state.customerName,
  'customerPhone': state.customerPhone,
  'paymentMethod': state.paymentMethod,
  'referenceNote': state.referenceNote,
  'cashReceived': state.cashReceived.cents,
  'discountPercent': state.discountPercent,
};

CartState cartStateFromJson(Map<String, dynamic> json) => CartState(
  items: (json['items'] as List)
      .map((raw) => cartItemFromJson(raw as Map<String, dynamic>))
      .toList(),
  saleType: json['saleType'] as String,
  discount: Money(json['discount'] as int),
  customerName: json['customerName'] as String,
  customerPhone: json['customerPhone'] as String,
  paymentMethod: json['paymentMethod'] as String,
  referenceNote: json['referenceNote'] as String,
  cashReceived: Money(json['cashReceived'] as int),
  // (a cart saved by a version before 2.1.5 has none)
  discountPercent: json['discountPercent'] is int ? json['discountPercent'] as int : 0,
);

Map<String, dynamic> cartItemToJson(CartItem item) => {
  'productId': item.productId,
  'name': item.name,
  'unitPriceCents': item.unitPrice.cents,
  'costPriceCents': item.costPrice.cents,
  'quantity': item.quantity,
  if (item.retailPrice != null) 'retailPriceCents': item.retailPrice!.cents,
  if (item.wholesalePrice != null) 'wholesalePriceCents': item.wholesalePrice!.cents,
  if (item.packName != null) 'packName': item.packName,
  if (item.packUnits != null) 'packUnits': item.packUnits,
  if (item.wholesale != null) 'wholesale': item.wholesale,
};

/// A line saved by an older version has no 'wholesale': it is at the cart's own Retail/Wholesale choice, as it was.
CartItem cartItemFromJson(Map<String, dynamic> json) => CartItem(
  productId: json['productId'] as String?,
  name: json['name'] as String,
  unitPrice: Money(json['unitPriceCents'] as int),
  costPrice: Money(json['costPriceCents'] as int),
  quantity: json['quantity'] as int,
  retailPrice: json['retailPriceCents'] is int ? Money(json['retailPriceCents'] as int) : null,
  wholesalePrice: json['wholesalePriceCents'] is int ? Money(json['wholesalePriceCents'] as int) : null,
  packName: json['packName'] is String ? json['packName'] as String : null,
  packUnits: json['packUnits'] is int ? json['packUnits'] as int : null,
  wholesale: json['wholesale'] is bool ? json['wholesale'] as bool : null,
);
