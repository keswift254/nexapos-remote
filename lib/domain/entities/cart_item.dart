import 'package:freezed_annotation/freezed_annotation.dart';
import '../../core/utils/money.dart';

part 'cart_item.freezed.dart';

/// One line in an in-progress sale, before checkout. Not persisted as
/// its own table - CheckoutService turns a list of these into sale_items
/// rows (plus stock movements) atomically at checkout time.
///
/// [unitPrice] is carried on the cart line rather than re-read from the
/// product at checkout, matching PHP's checkout route (it trusts
/// whatever price the client sent, since retail-vs-wholesale selection
/// and any manual discounting already happened when the item was added
/// to the cart). [costPrice] is snapshotted the same way so sale_items
/// always has an accurate profit basis even if the product's cost
/// changes later. [productId] null means a manual (non-catalog) item,
/// which CheckoutService never stock-checks or stock-decrements.
@freezed
abstract class CartItem with _$CartItem {
  const factory CartItem({
    String? productId,
    required String name,
    required Money unitPrice,
    required Money costPrice,
    required int quantity,
    // The catalog prices at the moment the product was added, kept so that
    // switching the sale between retail and wholesale can re-price the lines
    // already in the cart (null for a manual item, which has no catalog price).
    Money? retailPrice,
    Money? wholesalePrice,
    // Chemist features: a line of packs ("Strip" of 10): quantity counts packs, the prices above are the pack's and
    // costPrice is a pack's cost (the product's unit cost x packUnits). Null on a line of single units.
    String? packName,
    int? packUnits,
    // Whether this line is at the wholesale price (1.0.101: each line of a sale can be retail or wholesale). The cart
    // sets it: a line goes in at the cart's Retail/Wholesale choice and can be switched on its own. Null on a line made
    // without it (a cart saved by an older version, a recorded line that does not say): it is at the sale's own type.
    // A product without a wholesale price sells at its retail price either way, as it always has.
    bool? wholesale,
  }) = _CartItem;

  const CartItem._();

  bool get isManual => productId == null;

  /// This line at the price for [saleType] - unchanged for a manual item. The same rule as Product.priceFor: a
  /// wholesale price that was never set means the retail price. A line whose catalog prices are not known (yet) only
  /// takes the sale type: its price is filled in with the catalog prices.
  CartItem repricedFor(String saleType) => atWholesale(saleType == 'wholesale');

  /// This line sold at the wholesale price ([wholesale] true) or the retail price - unchanged for a manual item.
  CartItem atWholesale(bool wholesale) {
    if (isManual) return this;
    final retail = retailPrice;
    final wholesalePrice = this.wholesalePrice;
    if (retail == null || wholesalePrice == null) return wholesale == this.wholesale ? this : copyWith(wholesale: wholesale);
    final price = wholesale && wholesalePrice > const Money.zero() ? wholesalePrice : retail;
    return price == unitPrice && wholesale == this.wholesale ? this : copyWith(unitPrice: price, wholesale: wholesale);
  }

  /// Whether switching this line between retail and wholesale changes its price: a catalog line with a wholesale
  /// price of its own (the cart offers the switch only then).
  bool get hasWholesalePrice => !isManual && (wholesalePrice?.cents ?? 0) > 0;

  /// Whether this line is at the wholesale price in a sale of [saleType] (a line that does not say is at the sale's).
  bool wholesaleIn(String saleType) => wholesale ?? saleType == 'wholesale';

  /// What the sale line records in a sale of [saleType]: 'wholesale' or 'retail' (null for a manual item, which has no
  /// catalog price).
  String? priceTypeIn(String saleType) => isManual ? null : (wholesaleIn(saleType) ? 'wholesale' : 'retail');

  Money get lineTotal => unitPrice * quantity;

  /// Single units this line takes off the shelf.
  int get units => quantity * (packUnits ?? 1);

  /// "Strip (10)" for a pack line, null for single units.
  String? get packLabel => packName == null ? null : '$packName (${packUnits ?? 1})';

  /// The line's name in the cart: "Panadol Strip (10)" for a pack line, else the name.
  String get displayName => packName == null ? name : '$name $packLabel';

  /// Tells the lines of one cart apart (a product can have a line of single units and one per pack).
  String get lineId => '${productId ?? ''}|${packName ?? ''}';

  /// Whether [other] is the same product sold the same way (the same pack, or both single units) - the cart keeps
  /// one line for each.
  bool sameLineAs(CartItem other) =>
      !isManual && productId == other.productId && packName == other.packName;
}
