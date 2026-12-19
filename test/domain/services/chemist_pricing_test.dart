import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/domain/entities/business_settings.dart';
import 'package:nexapos_mobile/domain/services/chemist_pricing.dart';

/// Chemist features, the product form's prices (owner, 2026-12-07): cost = retail x 0.75, not rounded any further;
/// wholesale = cost x 1.111, rounded to the nearest 5.
void main() {
  const cost = BusinessSettings.defaultCostFactor;
  const wholesale = BusinessSettings.defaultWholesaleFactor;

  test('the owner\'s formula, on whole and odd prices', () {
    for (final (retail, expectedCost, expectedWholesale) in [
      (10000, 7500, 8500), // 100 -> 75 -> 83.325 -> 85
      (3300, 2475, 2500), // 33 -> 24.75 -> 27.497 -> 25
      (1000, 750, 1000), // 10 -> 7.50 -> 8.33 -> 10
      (2000, 1500, 1500), // 20 -> 15 -> 16.665 -> 15
      (4999, 3749, 4000), // 49.99 -> 37.4925 -> 37.49 -> 41.65 -> 40
      (100, 75, 83), // 1 -> 0.75 -> 0.83 (the nearest 5 would be 0: to the cent instead)
      (200, 150, 167), // 2 -> 1.50 -> 1.67 (the owner's report: gave 0.00)
      (1400, 1050, 1167), // 14 -> 10.50 -> 11.67 (the nearest 5 would be 10, below the cost)
      (400, 300, 333), // 4 -> 3.00 -> 3.33 (the nearest 5 would be 5, above the retail price)
      (25000, 18750, 21000), // 250 -> 187.50 -> 208.31 -> 210
    ]) {
      final c = autoCostPrice(Money(retail), cost);
      expect(c, Money(expectedCost), reason: 'cost of $retail');
      expect(autoWholesalePrice(c, wholesale, retail: Money(retail)), Money(expectedWholesale), reason: 'wholesale of $retail');
      final w = autoWholesalePrice(c, wholesale, retail: Money(retail));
      expect(w.cents >= c.cents && w.cents <= retail, isTrue, reason: 'between cost and retail for $retail');
    }
  });

  test('a cost typed by hand, with no retail price yet, never gives a wholesale price below it', () {
    expect(autoWholesalePrice(const Money(200), wholesale), const Money(222)); // 2 -> 2.22 (nearest 5 would be 0)
    expect(autoWholesalePrice(const Money(1100), wholesale), const Money(1222)); // 11 -> 12.22 (would be 10)
    expect(autoWholesalePrice(const Money(300), wholesale), const Money(500)); // 3 -> 3.33 -> 5: no retail to cap it
    for (var cents = 1; cents <= 5000; cents += 7) {
      expect(autoWholesalePrice(Money(cents), wholesale).cents >= cents, isTrue, reason: 'cost $cents');
    }
  });

  test('halfway to the next 5 goes up', () {
    // 75.00 x 1.1 = 82.50, exactly halfway between 80 and 85; 74.99 x 1.1 = 82.489 is just under
    expect(autoWholesalePrice(const Money(7500), 11000), const Money(8500));
    expect(autoWholesalePrice(const Money(7499), 11000), const Money(8000));
  });

  test('nothing for no price', () {
    expect(autoCostPrice(const Money.zero(), cost), const Money.zero());
    expect(autoWholesalePrice(const Money.zero(), wholesale), const Money.zero());
    expect(autoCostPrice(const Money(-500), cost), const Money.zero());
  });

  test('factors as the owner types and reads them', () {
    expect(parsePriceFactor('0.75'), 7500);
    expect(parsePriceFactor(' 1.111 '), 11110);
    expect(parsePriceFactor('1'), 10000);
    expect(parsePriceFactor('10'), 100000);
    expect(parsePriceFactor('0.01'), 100);
    expect(parsePriceFactor('0.009'), isNull);
    expect(parsePriceFactor('10.5'), isNull);
    expect(parsePriceFactor('abc'), isNull);
    expect(parsePriceFactor(''), isNull);
    expect(priceFactorLabel(7500), '0.75');
    expect(priceFactorLabel(11110), '1.111');
    expect(priceFactorLabel(10000), '1');
    expect(priceFactorLabel(12345), '1.2345');
  });

  test('the receipt lines from the business details', () {
    const shop = BusinessSettings(businessName: 'Afya', currency: 'KES', paperWidthMm: 58);
    expect(shop.receiptHeaderLines, isEmpty);
    expect(shop.receiptPaymentLine, isNull);
    final full = shop.copyWith(
      address: 'Moi Avenue',
      poBox: '123-00100 Nairobi',
      phone: '0712 345678',
      email: 'afya@example.com',
    );
    expect(full.receiptHeaderLines, ['Moi Avenue', 'P.O. Box 123-00100 Nairobi', 'Tel: 0712 345678', 'Email: afya@example.com']);
    expect(shop.copyWith(poBox: 'P.O. Box 9').poBoxLine, 'P.O. Box 9', reason: 'not "P.O. Box P.O. Box 9"');
    expect(shop.copyWith(poBox: 'po box 9').poBoxLine, 'po box 9');
    expect(shop.copyWith(poBox: 'Box 9').poBoxLine, 'Box 9');
    expect(shop.copyWith(phone: 'Tel 0712').phoneLine, 'Tel 0712');
    expect(shop.copyWith(receiptPaymentType: 'paybill', receiptPaymentNumber: '522522', receiptPaymentAccount: '77')
        .receiptPaymentLine, 'Paybill: 522522  Acc: 77');
    expect(shop.copyWith(receiptPaymentType: 'paybill', receiptPaymentNumber: '522522').receiptPaymentLine,
        'Paybill: 522522');
    expect(shop.copyWith(receiptPaymentType: 'buy_goods', receiptPaymentNumber: '8812345').receiptPaymentLine,
        'Buy Goods Till: 8812345');
    expect(shop.copyWith(receiptPaymentType: 'pochi', receiptPaymentNumber: '0712345678').receiptPaymentLine,
        'Pochi la Biashara: 0712345678');
    expect(shop.copyWith(receiptPaymentType: 'pochi').receiptPaymentLine, isNull, reason: 'no number');
  });
}
