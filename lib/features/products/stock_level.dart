import 'package:flutter/material.dart';

import '../../domain/entities/product.dart';

/// The colour of a product's stock count (owner, 2026-12-19): green above its reorder level, red at or below it - the
/// same line the dashboard's Low Stock count draws (Product.isLowStock).
Color stockLevelColor(BuildContext context, Product product) {
  final scheme = Theme.of(context).colorScheme;
  if (product.isLowStock) return scheme.error;
  return scheme.brightness == Brightness.light ? const Color(0xFF1B6B2F) : const Color(0xFF7DD48F);
}
