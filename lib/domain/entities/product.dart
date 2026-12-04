import 'package:freezed_annotation/freezed_annotation.dart';
import '../../core/utils/money.dart';
import 'product_pack.dart';

export 'product_pack.dart';

part 'product.freezed.dart';

@freezed
abstract class Product with _$Product {
  const factory Product({
    required String id,
    required String sku,
    required String name,
    required String categoryId,
    String? imagePath,
    String? barcode,
    required Money retailPrice,
    required Money wholesalePrice,
    required Money costPrice,
    required int stockQty,
    required int reorderLevel,
    required String status,
    // Chemist features (1.0.100): see products_table.dart.
    @Default(false) bool prescriptionOnly,
    @Default(<ProductPack>[]) List<ProductPack> packs,
  }) = _Product;

  const Product._();

  bool get isActive => status == 'active';

  /// The price this product sells at for [saleType] ('retail' or 'wholesale').
  /// A product whose wholesale price was never filled in (it is saved as zero)
  /// sells at its retail price rather than for nothing.
  Money priceFor(String saleType) => saleType == 'wholesale' && wholesalePrice > const Money.zero()
      ? wholesalePrice
      : retailPrice;

  bool get isLowStock => stockQty <= reorderLevel;

  /// The pack of this product called [name], or null (also for a pack it no longer has).
  ProductPack? packNamed(String? name) {
    if (name == null) return null;
    for (final pack in packs) {
      if (pack.name == name) return pack;
    }
    return null;
  }
}
