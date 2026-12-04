import 'dart:convert';

import '../../core/utils/money.dart';

/// A pack size a product is also sold in (Chemist features, 1.0.100): "Strip" of 10 at KSh 50, "Box" of 100 at
/// KSh 450. The product's own prices and stock are per single unit; selling a pack takes [units] single units off the
/// shelf. Stored on the product as JSON (products.packs) so it travels with the product through sync.
class ProductPack {
  final String name;
  final int units;
  final Money retailPrice;

  /// Zero = not set: a wholesale sale of this pack is at [retailPrice], like a product without a wholesale price.
  final Money wholesalePrice;

  const ProductPack({
    required this.name,
    required this.units,
    required this.retailPrice,
    this.wholesalePrice = const Money.zero(),
  });

  static const maxNameLength = 30;
  static const maxUnits = 10000;

  Money priceFor(String saleType) =>
      saleType == 'wholesale' && wholesalePrice > const Money.zero() ? wholesalePrice : retailPrice;

  /// "Strip (10)" - how a pack is named on the till, the receipt and in reports.
  String get label => '$name ($units)';

  Map<String, dynamic> toJson() => {
        'name': name,
        'units': units,
        'retailPriceCents': retailPrice.cents,
        'wholesalePriceCents': wholesalePrice.cents,
      };

  /// Null for anything that is not a usable pack (a till never sells a pack it cannot read).
  static ProductPack? fromJson(Object? json) {
    if (json is! Map) return null;
    final name = json['name'];
    final units = json['units'];
    final retail = json['retailPriceCents'];
    final wholesale = json['wholesalePriceCents'];
    if (name is! String || name.trim().isEmpty || units is! int || units < 2 || units > maxUnits) return null;
    if (retail is! int || retail < 1) return null;
    return ProductPack(
      name: name.trim(),
      units: units,
      retailPrice: Money(retail),
      wholesalePrice: wholesale is int && wholesale > 0 ? Money(wholesale) : const Money.zero(),
    );
  }

  /// The packs column as stored: null or anything unreadable is no packs.
  static List<ProductPack> listFromColumn(String? column) {
    if (column == null || column.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(column);
      if (decoded is! List) return const [];
      return [for (final entry in decoded) ?ProductPack.fromJson(entry)];
    } catch (_) {
      return const [];
    }
  }

  /// What is stored for [packs]. "[]" is a product whose packs were taken away (it travels to every till), unlike NULL,
  /// which is "not known" (see ProductRepositoryImpl.update).
  static String listToColumn(List<ProductPack> packs) => jsonEncode([for (final pack in packs) pack.toJson()]);

  @override
  bool operator ==(Object other) =>
      other is ProductPack &&
      other.name == name &&
      other.units == units &&
      other.retailPrice == retailPrice &&
      other.wholesalePrice == wholesalePrice;

  @override
  int get hashCode => Object.hash(name, units, retailPrice, wholesalePrice);

  @override
  String toString() => 'ProductPack($label, ${retailPrice.cents}/${wholesalePrice.cents})';
}
