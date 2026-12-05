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
  }) = _SaleItem;

  const SaleItem._();

  /// Single units this line moved (a refund line's quantity is negative, and so is this).
  int get units => quantity * (packUnits ?? 1);

  /// "Strip (10)" for a pack line, null for single units.
  String? get packLabel => packName == null ? null : '$packName (${packUnits ?? 1})';

  /// The line's name on a receipt: "Panadol Strip (10)" for a pack line, else the item name.
  String get displayName => packName == null ? itemName : '$itemName $packLabel';
}
