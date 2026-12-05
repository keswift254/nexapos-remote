import 'package:freezed_annotation/freezed_annotation.dart';
import '../../core/utils/money.dart';

part 'sale_item.freezed.dart';

/// [productId] is nullable for manual (non-catalog) items. [itemName] and
/// [costPrice] are snapshotted at sale time so a later product rename or
/// price change never rewrites history - matches PHP's sale_items
/// intent, which is why this table stores its own name/cost rather than
/// joining to products for them.
@freezed
abstract class SaleItem with _$SaleItem {
  const factory SaleItem({
    required String id,
    required String saleId,
    String? productId,
    required String itemName,
    required int quantity,
    required Money unitPrice,
    required Money costPrice,
    required Money lineTotal,
    // Refund lines only: the line of the original sale this one gives back.
    String? refundOfItemId,
    // Chemist features: a line sold by the pack - quantity counts packs of packUnits single units each (null on a line
    // of single units).
    String? packName,
    int? packUnits,
    // The price the line was sold at: 'retail' or 'wholesale' (1.0.101 on). Null on a manual item, and on a line
    // recorded before 1.0.101 or by a till that does not know it - the sale's own type said it then.
    String? priceType,
  }) = _SaleItem;

  const SaleItem._();

  /// Single units this line moved (a refund line's quantity is negative, and so is this).
  int get units => quantity * (packUnits ?? 1);

  /// "Strip (10)" for a pack line, null for single units.
  String? get packLabel => packName == null ? null : '$packName (${packUnits ?? 1})';

  /// The line's name on a receipt: "Panadol Strip (10)" for a pack line, else the item name.
  String get displayName => packName == null ? itemName : '$itemName $packLabel';

  bool get soldWholesale => priceType == 'wholesale';

  /// The line's name on a receipt of a sale with lines at both prices ([mixed], see [mixesRetailAndWholesale]):
  /// "Panadol (wholesale)" for a line sold at the wholesale price. Otherwise [displayName] (the sale type says it).
  String receiptName({required bool mixed}) => mixed && soldWholesale ? '$displayName (wholesale)' : displayName;
}

/// Whether a sale's [items] were sold partly at the retail price and partly at the wholesale price (1.0.101: each line
/// can be either). Its receipt then marks the wholesale lines and gives the sale type as "Retail and wholesale".
bool mixesRetailAndWholesale(List<SaleItem> items) =>
    items.any((item) => item.priceType == 'wholesale') && items.any((item) => item.priceType == 'retail');

/// The sale type a receipt shows: "Retail", "Wholesale", or "Retail and wholesale" for a sale whose lines mix them.
String saleTypeLabel(String saleType, List<SaleItem> items) {
  if (mixesRetailAndWholesale(items)) return 'Retail and wholesale';
  return saleType.isEmpty ? saleType : '${saleType[0].toUpperCase()}${saleType.substring(1)}';
}
