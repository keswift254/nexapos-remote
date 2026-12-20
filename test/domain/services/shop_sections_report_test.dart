import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/id_generator.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/local/sync_metadata.dart';
import 'package:nexapos_mobile/data/repositories/category_repository_impl.dart';
import 'package:nexapos_mobile/domain/entities/category.dart';
import 'package:nexapos_mobile/domain/entities/product.dart';
import 'package:nexapos_mobile/domain/services/reports_service.dart';
import 'package:nexapos_mobile/domain/services/shop_sections.dart';

import '../../support/shop_harness.dart';

/// Shop sections (2.1.16, owner 2026-12-21): Reports for Pharmacy (also by one of its categories), Cosmetics and General
/// store, from the same sales as the whole-shop report - each sale counting with only its lines in the section, at their
/// share of what the customer paid.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ShopHarness shop;
  late String antibiotics, painkillers, lipsticks;
  late String amoxil, panadol, lipstick;
  final day = DateTime(2026, 11, 16);

  Future<String> category(String name, String? section) async {
    final id = UuidIdGenerator().newId();
    await CategoryRepositoryImpl(shop.db, shop.db.categoriesDao, SyncMetadataService(shop.db), shop.clock, UuidIdGenerator())
        .create(Category(id: id, name: name, status: 'active', section: section));
    return id;
  }

  Future<String> product(String name, String categoryId, int price, int cost) async {
    final id = await shop.products.create(Product(
      id: '',
      sku: 'SKU-$name',
      name: name,
      categoryId: categoryId,
      retailPrice: Money(price),
      wholesalePrice: Money(price),
      costPrice: Money(cost),
      stockQty: 0,
      reorderLevel: 2,
      status: 'active',
    ));
    await shop.stock.applyMovement(productId: id, movementType: 'purchase', delta: 50);
    return id;
  }

  setUp(() async {
    shop = await ShopHarness.create();
    antibiotics = await category('Antibiotics', 'pharmacy');
    painkillers = await category('Painkillers', 'pharmacy');
    lipsticks = await category('Lipsticks', 'cosmetics');
    amoxil = await product('Amoxil', antibiotics, 10000, 6000); // 100.00, cost 60.00
    panadol = await product('Panadol', painkillers, 5000, 2000); // 50.00, cost 20.00
    lipstick = await product('Lipstick', lipsticks, 30000, 15000); // 300.00, cost 150.00
  });
  tearDown(() => shop.close());

  Future<ReportData> section(ShopSection section, {String? categoryId}) => shop.reports
      .sectionReportForRange(day, day.add(const Duration(days: 1)), section: section, categoryId: categoryId);

  Future<ReportData> whole() => shop.reports.reportForRange(day, day.add(const Duration(days: 1)));

  test('a mixed sale counts in each section with only its own items; the sections add up to the whole shop', () async {
    // 2 Amoxil (200.00) + 1 Lipstick (300.00) + 1 Widget (100.00, its category is in no section: General store)
    final sale = await shop.sell([
      shop.line(amoxil, 'Amoxil', 10000, 6000, 2),
      shop.line(lipstick, 'Lipstick', 30000, 15000, 1),
      shop.line(shop.widgetId, 'Widget', 10000, 6000, 1),
    ]);

    final pharmacy = await section(ShopSection.pharmacy);
    expect(pharmacy.salesTotal.cents, 20000);
    expect(pharmacy.transactionCount, 1);
    expect(pharmacy.sales.single.id, sale.id);
    expect(pharmacy.sales.single.itemNames, 'Amoxil x2', reason: 'only the pharmacy line');
    expect(pharmacy.sales.single.totalCents, 20000);
    expect(pharmacy.grossProfitTotal.cents, 8000);
    expect(pharmacy.cashReceivedTotal.cents, 20000);
    expect(pharmacy.isSectionReport, isTrue);

    final cosmetics = await section(ShopSection.cosmetics);
    expect(cosmetics.salesTotal.cents, 30000);
    expect(cosmetics.sales.single.itemNames, 'Lipstick x1');
    expect(cosmetics.grossProfitTotal.cents, 15000);

    final general = await section(ShopSection.general);
    expect(general.salesTotal.cents, 10000, reason: 'a category in no section is General store');
    expect(general.sales.single.itemNames, 'Widget x1');

    final all = await whole();
    expect(pharmacy.salesTotal.cents + cosmetics.salesTotal.cents + general.salesTotal.cents, all.salesTotal.cents);
    expect(pharmacy.grossProfitTotal.cents + cosmetics.grossProfitTotal.cents + general.grossProfitTotal.cents,
        all.grossProfitTotal.cents);
    expect(all.isSectionReport, isFalse);
    expect(all.categoryLines, isEmpty);
  });

  test('a discount is spread over the lines in proportion', () async {
    // 100.00 of Amoxil + 300.00 of Lipstick, 40.00 off: the customer paid 360.00 - Pharmacy's share is 90.00
    await shop.sell([
      shop.line(amoxil, 'Amoxil', 10000, 6000, 1),
      shop.line(lipstick, 'Lipstick', 30000, 15000, 1),
    ], discount: 4000);
    final pharmacy = await section(ShopSection.pharmacy);
    final cosmetics = await section(ShopSection.cosmetics);
    expect(pharmacy.salesTotal.cents, 9000);
    expect(cosmetics.salesTotal.cents, 27000);
    expect(pharmacy.grossProfitTotal.cents, 9000 - 6000);
    expect(pharmacy.salesTotal.cents + cosmetics.salesTotal.cents, (await whole()).salesTotal.cents);
  });

  test('Pharmacy by category: the breakdown, and one category on its own', () async {
    await shop.sell([shop.line(amoxil, 'Amoxil', 10000, 6000, 3), shop.line(panadol, 'Panadol', 5000, 2000, 2)]);
    await shop.sell([shop.line(panadol, 'Panadol', 5000, 2000, 1)]);

    final pharmacy = await section(ShopSection.pharmacy);
    expect(pharmacy.salesTotal.cents, 30000 + 15000);
    expect(pharmacy.categoryLines.map((l) => l.name), ['Antibiotics', 'Painkillers'], reason: 'largest sales first');
    final byName = {for (final l in pharmacy.categoryLines) l.name: l};
    expect(byName['Antibiotics']!.quantity, 3);
    expect(byName['Antibiotics']!.sales.cents, 30000);
    expect(byName['Antibiotics']!.profit.cents, 12000);
    expect(byName['Painkillers']!.quantity, 3);
    expect(byName['Painkillers']!.sales.cents, 15000);
    expect(byName['Painkillers']!.profit.cents, 9000);

    final onlyPainkillers = await section(ShopSection.pharmacy, categoryId: painkillers);
    expect(onlyPainkillers.salesTotal.cents, 15000);
    expect(onlyPainkillers.transactionCount, 2);
    expect(onlyPainkillers.sales.map((s) => s.itemNames).toSet(), {'Panadol x2', 'Panadol x1'});
    expect(onlyPainkillers.categoryLines.single.name, 'Painkillers');
  });

  test('refunds: counted in the section of the item that came back, and the sale shows it is part refunded', () async {
    final sale = await shop.sell([
      shop.line(amoxil, 'Amoxil', 10000, 6000, 2),
      shop.line(lipstick, 'Lipstick', 30000, 15000, 1),
    ]);
    await shop.mustRefund(sale, [await shop.choose(sale.id, lipstick, 1)], reason: 'Wrong shade');

    final cosmetics = await section(ShopSection.cosmetics);
    expect(cosmetics.refundsTotal.cents, 30000);
    expect(cosmetics.refunds.single.itemNames, 'Lipstick x1');
    expect(cosmetics.refunds.single.reason, 'Wrong shade');
    expect(cosmetics.grandTotal.cents, 0);
    expect(cosmetics.grossProfitTotal.cents, 0, reason: 'back on the shelf: its margin is gone');
    expect(cosmetics.sales.single.statusLabel, 'refunded', reason: 'all of its cosmetics came back');

    final pharmacy = await section(ShopSection.pharmacy);
    expect(pharmacy.refunds, isEmpty);
    expect(pharmacy.refundsTotal.cents, 0);
    expect(pharmacy.sales.single.statusLabel, 'paid', reason: 'none of its pharmacy items came back');
    expect((await whole()).sales.single.statusLabel, 'part refunded');
  });

  test('expenses: a section has its own; the whole shop has every one; one category has none', () async {
    await shop.sell([shop.line(amoxil, 'Amoxil', 10000, 6000, 1)]);
    Future<void> expense(String title, int cents, String? section) async => (await shop.expenses.create(
          expenseDate: day,
          title: title,
          amount: Money(cents),
          userId: shop.owner.id,
          section: section,
        ))
            .when(ok: (_) {}, failure: (m) => throw StateError(m));
    await expense('Pharmacist pay', 3000, 'pharmacy');
    await expense('Mirror', 1000, 'cosmetics');
    await expense('Rent', 5000, wholeShopExpense);
    await expense('Old kind', 700, null);

    final pharmacy = await section(ShopSection.pharmacy);
    expect(pharmacy.expenses.map((e) => e.title), ['Pharmacist pay']);
    expect(pharmacy.expensesTotal.cents, 3000);
    expect(pharmacy.netProfit.cents, 4000 - 3000);
    expect(pharmacy.grandTotal.cents, 10000 - 3000);
    expect((await section(ShopSection.cosmetics)).expensesTotal.cents, 1000);
    expect((await section(ShopSection.general)).expensesTotal.cents, 0, reason: 'whole-shop expenses are not General store');
    expect((await whole()).expensesTotal.cents, 3000 + 1000 + 5000 + 700);
    expect((await section(ShopSection.pharmacy, categoryId: antibiotics)).expenses, isEmpty);
  });

  test('an expense with a section that is not one is refused', () async {
    final result = await shop.expenses.create(
      expenseDate: day,
      title: 'X',
      amount: const Money(100),
      userId: shop.owner.id,
      section: 'bakery',
    );
    expect(result.isOk, isFalse);
  });

  test('a split sale: the cash recorded is shared out like the total', () async {
    // 100.00 Amoxil + 300.00 Lipstick = 400.00; 100.00 in cash, 300.00 to the till
    await shop.sellSplitTill([
      shop.line(amoxil, 'Amoxil', 10000, 6000, 1),
      shop.line(lipstick, 'Lipstick', 30000, 15000, 1),
    ], 10000);
    final pharmacy = await section(ShopSection.pharmacy);
    expect(pharmacy.cashReceivedTotal.cents, 2500);
    expect(pharmacy.mpesaTotal.cents, 7500);
    final cosmetics = await section(ShopSection.cosmetics);
    expect(cosmetics.cashReceivedTotal.cents + pharmacy.cashReceivedTotal.cents, 10000);
    expect(cosmetics.mpesaTotal.cents + pharmacy.mpesaTotal.cents, 30000);
  });

  test('moving a category to another section moves its sales in the report', () async {
    await shop.sell([shop.line(panadol, 'Panadol', 5000, 2000, 1)]);
    expect((await section(ShopSection.pharmacy)).salesTotal.cents, 5000);
    final repo = CategoryRepositoryImpl(
        shop.db, shop.db.categoriesDao, SyncMetadataService(shop.db), shop.clock, UuidIdGenerator());
    await repo.update((await repo.findById(painkillers))!.copyWith(section: 'general'));
    expect((await section(ShopSection.pharmacy)).salesTotal.cents, 0);
    expect((await section(ShopSection.general)).salesTotal.cents, 5000);
  });

  test('an item typed in at the till (no product) is General store', () async {
    await shop.sell([shop.line(null, 'Carrier bag', 1000, 0, 1)]);
    expect((await section(ShopSection.general)).salesTotal.cents, 1000);
    expect((await section(ShopSection.general)).categoryLines.single.name, 'No category');
  });
}
