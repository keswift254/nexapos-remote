import '../../core/utils/money.dart';
import '../entities/business_settings.dart';

/// Chemist features, the product form (owner, 2026-12-07): typing the retail price fills in
///   cost = retail x cost factor (0.75), to the cent - not rounded any further;
///   wholesale = cost x wholesale factor (1.111), rounded to the nearest 5.
/// Factors are in ten-thousandths (see [BusinessSettings.costFactor]). Integer arithmetic only, so 100.00 always gives
/// 75.00 and 85.00, never a float's 84.99.
Money autoCostPrice(Money retail, int costFactor) {
  if (retail.cents <= 0) return const Money.zero();
  return Money((retail.cents * costFactor + 5000) ~/ 10000);
}

/// See [autoCostPrice]. Halfway (82.50) goes up (85).
///
/// On a cheap item the nearest 5 can fall below the cost (cost 1.50 -> 1.67 -> 0; cost 11 -> 12.22 -> 10) or above
/// the retail price (cost 3 -> 3.33 -> 5 when retail is 4). Then the wholesale price is cost x factor to the cent
/// instead (1.67, 12.22, 3.33): never a loss, never more than retail (owner's report 2026-12-10, retail 2 gave 0.00).
Money autoWholesalePrice(Money cost, int wholesaleFactor, {Money? retail}) {
  if (cost.cents <= 0) return const Money.zero();
  // cents x ten-thousandths: one "5" (500 cents) is 5,000,000 of these
  final nearestFive = Money((cost.cents * wholesaleFactor + 2500000) ~/ 5000000 * 500);
  // (a retail price below the cost caps nothing: that product is sold at a loss whatever the wholesale price is)
  final cap = retail != null && retail.cents >= cost.cents ? retail.cents : null;
  if (nearestFive.cents >= cost.cents && nearestFive.cents > 0 && (cap == null || nearestFive.cents <= cap)) {
    return nearestFive;
  }
  final exact = (cost.cents * wholesaleFactor + 5000) ~/ 10000;
  return Money(cap != null && exact > cap ? cap : exact);
}

/// A factor as the owner types it ("0.75", "1.111") in ten-thousandths, or null when it is not a number in range.
int? parsePriceFactor(String text) {
  final value = double.tryParse(text.trim());
  if (value == null || value.isNaN || value.isInfinite) return null;
  final factor = (value * 10000).round();
  return factor < minPriceFactor || factor > maxPriceFactor ? null : factor;
}

/// A factor in ten-thousandths as the owner reads it: 7500 -> "0.75", 11110 -> "1.111", 10000 -> "1".
String priceFactorLabel(int factor) {
  var text = (factor / 10000).toStringAsFixed(4);
  text = text.replaceFirst(RegExp(r'0+$'), '');
  return text.endsWith('.') ? text.substring(0, text.length - 1) : text;
}
