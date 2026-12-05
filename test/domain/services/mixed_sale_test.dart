import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/sync/sync_table_registry.dart';
import 'package:nexapos_mobile/domain/entities/cart_item.dart';
import 'package:nexapos_mobile/domain/entities/sale.dart';
import 'package:nexapos_mobile/domain/entities/sale_item.dart';
import 'package:nexapos_mobile/domain/services/checkout_service.dart';

import '../../support/fake_shop_cloud.dart';
import '../../support/shop_harness.dart';
import '../../support/sync_device.dart';

/// 1.0.101: one sale can have lines at the retail price and lines at the wholesale price. Each line records which
/// (sale_items.priceType); the sale is recorded as wholesale or retail when all its lines are, and as the cart chose
/// when they mix; the receipt then says "Retail and wholesale" and marks the wholesale lines.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  CartItem line(String productId, {required int retail, required int wholesale, bool? atWholesale, int quantity = 1}) {
    final item = CartItem(
      productId: productId,
      name: 'Item $productId',
      unitPrice: Money(retail),
      costPrice: const Money(100),
      quantity: quantity,
      retailPrice: Money(retail),
      wholesalePrice: Money(wholesale),
    );
    return atWholesale == null ? item : item.atWholesale(atWholesale);
  }

  const delivery = CartItem(name: 'Delivery', unitPrice: Money(20000), costPrice: Money.zero(), quantity: 1);

  group('the type a sale is recorded with', () {
    test('every line at wholesale is a wholesale sale, every line at retail a retail one, whatever the cart chose', () {
      final a = line('a', retail: 1000, wholesale: 800, atWholesale: true);
      final b = line('b', retail: 500, wholesale: 400, atWholesale: true);
      expect(recordedSaleType([a, b], 'retail'), 'wholesale');
      expect(recordedSaleType([a.atWholesale(false), b.atWholesale(false)], 'wholesale'), 'retail');
    });

    test('a sale with both is recorded as the cart chose; manual items do not count', () {
      final mixed = [
        line('a', retail: 1000, wholesale: 800, atWholesale: true),
        line('b', retail: 500, wholesale: 400, atWholesale: false),
        delivery,
      ];
      expect(recordedSaleType(mixed, 'retail'), 'retail');
      expect(recordedSaleType(mixed, 'wholesale'), 'wholesale');
      expect(recordedSaleType([delivery], 'wholesale'), 'wholesale');
    });

    test('a line that does not say is at the type of its sale, as every line was before', () {
      final unsaid = line('a', retail: 1000, wholesale: 800);
      expect(unsaid.wholesale, isNull);
      expect(recordedSaleType([unsaid], 'wholesale'), 'wholesale');
      expect(recordedSaleType([unsaid], 'retail'), 'retail');
      expect(unsaid.priceTypeIn('wholesale'), 'wholesale');
      expect(unsaid.priceTypeIn('retail'), 'retail');
      expect(delivery.priceTypeIn('wholesale'), isNull);
    });

    test('a line switched on its own gets that price; a product without a wholesale price stays at retail', () {
      final a = line('a', retail: 1000, wholesale: 800);
      expect(a.atWholesale(true).unitPrice, const Money(800));
      expect(a.atWholesale(true).atWholesale(false).unitPrice, const Money(1000));
      final noWholesale = line('n', retail: 700, wholesale: 0);
      expect(noWholesale.hasWholesalePrice, isFalse);
      expect(noWholesale.atWholesale(true).unitPrice, const Money(700));
      expect(delivery.atWholesale(true), delivery, reason: 'a manual item keeps the price it was typed with');
      expect(delivery.hasWholesalePrice, isFalse);
    });
  });

  group('recording a sale', () {
    late ShopHarness h;

    setUp(() async => h = await ShopHarness.create());
    tearDown(() => h.close());

    Future<Sale> sell(List<CartItem> cart, {String saleType = 'retail'}) async {
      final result = await h.checkout.checkout(
        cart: cart,
        discount: const Money.zero(),
        saleType: saleType,
        paymentMethod: 'cash',
        userId: h.cashier.id,
      );
      return result.when(ok: (s) => s, failure: (m) => throw StateError(m));
    }

    test('each line records its own price type; a mixed sale is recorded as the cart chose', () async {
      final sale = await sell([
        line(h.widgetId, retail: 10000, wholesale: 8000, atWholesale: true, quantity: 2),
        line(h.gadgetId, retail: 25050, wholesale: 22000, atWholesale: false),
        delivery,
      ]);
      expect(sale.saleType, 'retail');
      expect(sale.subtotal, const Money(2 * 8000 + 25050 + 20000));
      final items = await h.saleItems.forSale(sale.id);
      final byProduct = {for (final item in items) item.productId: item};
      expect(byProduct[h.widgetId]!.priceType, 'wholesale');
      expect(byProduct[h.widgetId]!.unitPrice, const Money(8000));
      expect(byProduct[h.gadgetId]!.priceType, 'retail');
      expect(byProduct[null]!.priceType, isNull, reason: 'a manual item has no catalog price');
      expect(mixesRetailAndWholesale(items), isTrue);
      expect(saleTypeLabel(sale.saleType, items), 'Retail and wholesale');
    });

    test('a sale whose every line is at wholesale is a wholesale sale, even from a cart set to Retail', () async {
      final sale = await sell([
        line(h.widgetId, retail: 10000, wholesale: 8000, atWholesale: true),
        line(h.gadgetId, retail: 25050, wholesale: 22000, atWholesale: true),
      ]);
      expect(sale.saleType, 'wholesale');
      final items = await h.saleItems.forSale(sale.id);
      expect(items.map((i) => i.priceType), everyElement('wholesale'));
      expect(mixesRetailAndWholesale(items), isFalse);
      expect(saleTypeLabel(sale.saleType, items), 'Wholesale');
      expect(items.first.receiptName(mixed: false), items.first.displayName, reason: 'the sale type says it');
    });

    test('an ordinary sale is recorded exactly as before, its lines at the sale type', () async {
      final retail = await sell([line(h.widgetId, retail: 10000, wholesale: 8000)]);
      expect(retail.saleType, 'retail');
      expect((await h.saleItems.forSale(retail.id)).single.priceType, 'retail');
      final wholesale = await sell([line(h.gadgetId, retail: 25050, wholesale: 22000)], saleType: 'wholesale');
      expect(wholesale.saleType, 'wholesale');
      expect((await h.saleItems.forSale(wholesale.id)).single.priceType, 'wholesale');
    });

    test('the receipt marks the wholesale lines of a mixed sale only', () async {
      final sale = await sell([
        line(h.widgetId, retail: 10000, wholesale: 8000, atWholesale: true),
        line(h.gadgetId, retail: 25050, wholesale: 22000, atWholesale: false),
      ]);
      final items = await h.saleItems.forSale(sale.id);
      final mixed = mixesRetailAndWholesale(items);
      final names = {for (final item in items) item.productId: item.receiptName(mixed: mixed)};
      expect(names[h.widgetId], 'Widget (wholesale)');
      expect(names[h.gadgetId], 'Gadget');
    });

    test('a line recorded before 1.0.101 (no price type) marks nothing and the sale type reads as before', () {
      const old = SaleItem(
        id: 'i1',
        saleId: 's1',
        productId: 'p1',
        itemName: 'Sugar',
        quantity: 1,
        unitPrice: Money(100),
        costPrice: Money(50),
        lineTotal: Money(100),
      );
      expect(mixesRetailAndWholesale([old, old.copyWith(id: 'i2', priceType: 'wholesale')]), isFalse);
      expect(saleTypeLabel('wholesale', [old]), 'Wholesale');
      expect(saleTypeLabel('retail', const []), 'Retail');
      expect(old.receiptName(mixed: true), 'Sugar');
    });

    test('the sales report says a sale mixes them', () async {
      await sell([
        line(h.widgetId, retail: 10000, wholesale: 8000, atWholesale: true),
        line(h.gadgetId, retail: 25050, wholesale: 22000, atWholesale: false),
      ]);
      await sell([line(h.widgetId, retail: 10000, wholesale: 8000)], saleType: 'wholesale');
      await sell([line(h.gadgetId, retail: 25050, wholesale: 22000)]);
      final day = await h.reports.reportForRange(DateTime(2026, 11, 16), DateTime(2026, 11, 17));
      expect(day.sales.map((s) => s.saleType).toList()..sort(), ['retail', 'retail + wholesale', 'wholesale']);
    });

    test('a refund gives each line back at the price it was sold at, and records no price type (as the Lite till)', () async {
      final sale = await sell([
        line(h.widgetId, retail: 10000, wholesale: 8000, atWholesale: true),
        line(h.gadgetId, retail: 25050, wholesale: 22000, atWholesale: false),
      ]);
      final refund = await h.mustRefund(sale, await h.everything(sale.id));
      final back = {for (final item in await h.saleItems.forSale(refund.id)) item.productId: item};
      expect(back[h.widgetId]!.lineTotal, const Money(-8000));
      expect(back[h.gadgetId]!.lineTotal, const Money(-25050));
      expect(back.values.map((item) => item.priceType), everyElement(isNull));
    });

    test('an M-Pesa sale that was not paid comes back to the cart with each line at its own price', () async {
      final begun = await h.checkout.beginPaystackSale(
        cart: [
          line(h.widgetId, retail: 10000, wholesale: 8000, atWholesale: true),
          line(h.gadgetId, retail: 25050, wholesale: 22000, atWholesale: false),
        ],
        discount: const Money.zero(),
        saleType: 'retail',
        userId: h.cashier.id,
        saleNumber: await h.checkout.generateSaleNumber(),
        paystackReference: 'REF-MIX',
      );
      final sale = begun.when(ok: (s) => s, failure: (m) => throw StateError(m));
      final again = {for (final item in await h.checkout.cartItemsForSale(sale.id)) item.productId: item};
      expect(again[h.widgetId]!.wholesale, isTrue);
      expect(again[h.widgetId]!.unitPrice, const Money(8000));
      expect(again[h.gadgetId]!.wholesale, isFalse);
    });
  });

  group('sync', () {
    late SyncDevice till;

    setUp(() async {
      till = await SyncDevice.create('PC', FakeShopCloud(), HarnessClock(DateTime.utc(2027, 1, 15, 9)));
      await till.openShop();
    });
    tearDown(() => till.db.close());

    Future<List<Map<String, dynamic>>> sentLines() => syncTableAdapters['sale_items']!.pendingRowsJson(till.db, till.id, 0);

    test('a sale line sends its price type; one that does not know it leaves it out', () async {
      final drinks = await till.addCategory('Drinks');
      final soda = await till.addProduct('Soda', drinks, 6000, 40);
      await till.sell(soda, 2);
      expect((await sentLines()).single['priceType'], 'retail');

      // As a line pulled from a till running an older version is held: no price type.
      await till.db.customStatement('UPDATE sale_items SET price_type = NULL');
      expect((await sentLines()).single.containsKey('priceType'), isFalse);
    });

    test('filling in what the shop knows writes a price type only where there is none, and only a real one', () async {
      final drinks = await till.addCategory('Drinks');
      final soda = await till.addProduct('Soda', drinks, 6000, 40);
      await till.sell(soda, 1);
      await till.sell(soda, 1);
      final ids = [for (final row in await till.db.select(till.db.saleItems).get()) row.id]..sort();
      await till.db.customStatement('UPDATE sale_items SET price_type = NULL WHERE id = ?', [ids[0]]);

      await till.sync.fillInChemistFields('sale_items', [
        {'id': ids[0], 'priceType': 'wholesale'},
        {'id': ids[1], 'priceType': 'wholesale'},
      ]);
      var rows = {for (final row in await till.db.select(till.db.saleItems).get()) row.id: row.priceType};
      expect(rows[ids[0]], 'wholesale', reason: 'filled in');
      expect(rows[ids[1]], 'retail', reason: 'never written over');

      await till.db.customStatement('UPDATE sale_items SET price_type = NULL WHERE id = ?', [ids[0]]);
      await till.sync.fillInChemistFields('sale_items', [
        {'id': ids[0], 'priceType': 'cheap'},
      ]);
      rows = {for (final row in await till.db.select(till.db.saleItems).get()) row.id: row.priceType};
      expect(rows[ids[0]], isNull, reason: 'not a price type');
    });

    test('two tills share the price types of a mixed sale through the shop', () async {
      final clock = HarnessClock(DateTime.utc(2027, 1, 15, 9));
      final cloud = FakeShopCloud(now: clock.now);
      final pc = await SyncDevice.create('PC', cloud, clock);
      addTearDown(pc.db.close);
      await pc.openShop();
      final drinks = await pc.addCategory('Drinks');
      final soda = await pc.addProduct('Soda', drinks, 6000, 40);
      final juice = await pc.addProduct('Juice', drinks, 9000, 40);
      CartItem one(String id, String name, int price, bool wholesale) => CartItem(
          productId: id, name: name, unitPrice: Money(price), costPrice: const Money(100), quantity: 1, wholesale: wholesale);
      final result = await pc.checkout.checkout(
        cart: [one(soda, 'Soda', 6000, true), one(juice, 'Juice', 9000, false)],
        discount: const Money.zero(),
        saleType: 'retail',
        paymentMethod: 'cash',
        userId: (await pc.db.select(pc.db.users).get()).firstWhere((u) => u.status == 'active').id,
      );
      final sale = result.when(ok: (s) => s, failure: (m) => throw StateError(m));
      await pc.syncWithCloud();

      final laptop = await SyncDevice.create('Laptop', cloud, clock);
      addTearDown(laptop.db.close);
      await laptop.join();
      final lines = await (laptop.db.select(laptop.db.saleItems)..where((i) => i.saleId.equals(sale.id))).get();
      expect({for (final l in lines) l.productId: l.priceType}, {soda: 'wholesale', juice: 'retail'});
    });
  });
}
