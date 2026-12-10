import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/local/database.dart' hide Product, Sale;
import 'package:nexapos_mobile/data/repositories/business_settings_repository_impl.dart';
import 'package:nexapos_mobile/data/sync/sync_table_registry.dart';
import 'package:nexapos_mobile/domain/entities/business_settings.dart';
import 'package:nexapos_mobile/domain/entities/product.dart';
import 'package:nexapos_mobile/domain/services/expiry_service.dart';
import 'package:nexapos_mobile/domain/services/stock_service.dart';

import '../../support/fake_shop_cloud.dart';
import '../../support/shop_harness.dart' show HarnessClock;
import '../../support/sync_device.dart';

/// Chemist features (1.0.100), the data underneath: packs stored on the product, batches and expiry dates on stock
/// coming in, what is left of each batch, writing expired stock off - and the guard that keeps a till running an
/// older version from wiping any of it.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('ProductPack', () {
    const strip = ProductPack(name: 'Strip', units: 10, retailPrice: Money(5000), wholesalePrice: Money(4500));
    const box = ProductPack(name: 'Box', units: 100, retailPrice: Money(45000));

    test('packs are stored and read back exactly', () {
      final column = ProductPack.listToColumn([strip, box]);
      expect(ProductPack.listFromColumn(column), [strip, box]);
      expect(jsonDecode(column), [
        {'name': 'Strip', 'units': 10, 'retailPriceCents': 5000, 'wholesalePriceCents': 4500},
        {'name': 'Box', 'units': 100, 'retailPriceCents': 45000, 'wholesalePriceCents': 0},
      ]);
    });

    test('no packs is stored as an empty list, and nothing or anything unreadable reads as no packs', () {
      expect(ProductPack.listToColumn(const []), '[]');
      for (final column in [null, '', '  ', 'not json', '{"name":"Strip"}', '42', 'null']) {
        expect(ProductPack.listFromColumn(column), isEmpty, reason: column);
      }
    });

    test('a pack the till cannot sell properly is left out, the rest are kept', () {
      final column = jsonEncode([
        {'name': 'Strip', 'units': 10, 'retailPriceCents': 5000},
        {'name': 'One', 'units': 1, 'retailPriceCents': 500}, // a "pack" of one is a single unit
        {'name': 'Free', 'units': 10, 'retailPriceCents': 0}, // no price
        {'name': '  ', 'units': 10, 'retailPriceCents': 5000}, // no name
        {'name': 'Huge', 'units': 10001, 'retailPriceCents': 5000},
        {'name': 'Text', 'units': '10', 'retailPriceCents': 5000},
        'Box',
      ]);
      expect(ProductPack.listFromColumn(column),
          [const ProductPack(name: 'Strip', units: 10, retailPrice: Money(5000))]);
    });

    test('a wholesale sale of a pack without a wholesale price is at its retail price', () {
      expect(strip.priceFor('wholesale'), const Money(4500));
      expect(strip.priceFor('retail'), const Money(5000));
      expect(box.priceFor('wholesale'), const Money(45000));
      expect(strip.label, 'Strip (10)');
    });
  });

  test('an expiry date must be a real calendar date written YYYY-MM-DD', () {
    for (final good in ['2027-02-28', '2028-02-29', '2026-12-31', '2000-01-01']) {
      expect(isExpiryDate(good), isTrue, reason: good);
    }
    for (final bad in ['2027-02-29', '2026-02-30', '2026-13-01', '2026-00-10', '2027-2-28', '28/02/2027', '1999-12-31',
        '2201-01-01', '2027-02-28 ', '']) {
      expect(isExpiryDate(bad), isFalse, reason: bad);
    }
  });

  test('an expiry is shown and typed as month and year (MM-YYYY), and stored as the month\'s last day', () {
    expect(expiryDateLabel('2027-01-31'), '01-2027');
    expect(expiryDateLabel('2027-01-05'), '01-2027', reason: 'a 2.1.5 date with another day shows its month');
    expect(expiryDateLabel('not a date'), 'not a date');
    expect(expiryDateForStorage('01-2027'), '2027-01-31');
    expect(expiryDateForStorage(' 1/2027 '), '2027-01-31');
    expect(expiryDateForStorage('02.2028'), '2028-02-29', reason: 'leap year');
    expect(expiryDateForStorage('02 2027'), '2027-02-28');
    expect(expiryDateForStorage('12-2026'), '2026-12-31');
    expect(expiryDateForStorage('05-01-2027'), '2027-01-31', reason: 'a full date (as 2.1.5 took) counts as its month');
    expect(expiryDateForStorage(''), '');
    expect(expiryDateForStorage('2027-01-31'), '2027-01-31', reason: 'the stored form is taken as it is');
    for (final bad in ['13-2027', '00-2027', '31-02-2027', '05-01-27', '2027']) {
      expect(isExpiryDate(expiryDateForStorage(bad)), isFalse, reason: bad);
    }
    for (final stored in ['2027-01-31', '2028-02-29', '2026-12-31']) {
      expect(expiryDateForStorage(expiryDateLabel(stored)), stored, reason: 'shown and typed back is the same month');
    }
    expect(endOfMonthExpiry(2026, 12), '2026-12-31');
    expect(endOfMonthExpiry(2027, 4), '2027-04-30');
  });

  group('what is left of each batch', () {
    ReceivedBatch batch(String expiry, int received, [String? number]) =>
        ReceivedBatch(batchNumber: number, expiryDate: expiry, received: received);

    test('the stock on the shelf is the latest-expiring stock (earliest expiry goes out first)', () {
      final batches = [batch('2027-01-31', 10, 'A'), batch('2027-06-30', 20, 'B'), batch('2027-03-31', 15, 'C')];
      expect(remainingPerBatch(batches, 45), [10, 20, 15]);
      expect(remainingPerBatch(batches, 30), [0, 20, 10]);
      expect(remainingPerBatch(batches, 25), [0, 20, 5]);
      expect(remainingPerBatch(batches, 3), [0, 3, 0]);
      expect(remainingPerBatch(batches, 0), [0, 0, 0]);
    });

    test('a batch never shows more than it received (the rest of the stock came in without an expiry date)', () {
      expect(remainingPerBatch([batch('2027-01-31', 10), batch('2027-06-30', 20)], 500), [10, 20]);
    });

    test('stock below zero shows nothing left', () {
      expect(remainingPerBatch([batch('2027-01-31', 10)], -4), [0]);
    });
  });

  group('batches, expiring soon and writing off', () {
    late SyncDevice shop;
    late HarnessClock clock;
    late ExpiryService expiry;
    late String panadol;

    setUp(() async {
      clock = HarnessClock(DateTime.utc(2027, 1, 15, 9));
      shop = await SyncDevice.create('PC', FakeShopCloud(), clock);
      await shop.openShop();
      final medicine = await shop.addCategory('Medicine');
      panadol = await shop.addProduct('Panadol', medicine, 1000, 0);
      expiry = ExpiryService(shop.db, shop.stock, clock);
    });
    tearDown(() => shop.db.close());

    Future<void> receive(int quantity, String? batchNumber, String? expiryDate) async {
      final result = await shop.stock.applyMovement(
        productId: panadol,
        movementType: 'adjustment',
        delta: quantity,
        batchNumber: batchNumber,
        expiryDate: expiryDate,
      );
      result.when(ok: (_) {}, failure: (m) => fail(m));
    }

    Future<int> stockOf(String productId) async => (await shop.products.findById(productId))!.stockQty;

    test('stock coming in keeps its batch and expiry date; stock going out never does', () async {
      await receive(10, ' BN-1 ', '2027-03-01');
      final sold = await shop.stock.applyMovement(
          productId: panadol, movementType: 'adjustment', delta: -2, batchNumber: 'BN-1', expiryDate: '2027-03-01');
      sold.when(ok: (_) {}, failure: (m) => fail(m));
      final movements = await (shop.db.select(shop.db.stockMovements)
            ..where((m) => m.productId.equals(panadol))
            ..orderBy([(m) => OrderingTerm.asc(m.localRev)]))
          .get();
      final batched = movements.where((m) => m.batchNumber != null || m.expiryDate != null).toList();
      expect(batched, hasLength(1));
      expect(batched.single.quantity, 10);
      expect(batched.single.batchNumber, 'BN-1');
      expect(batched.single.expiryDate, '2027-03-01');
    });

    test('a wrong expiry date or an over-long batch number is refused and nothing changes', () async {
      for (final bad in ['2027-02-30', '01/03/2027']) {
        final result = await shop.stock
            .applyMovement(productId: panadol, movementType: 'adjustment', delta: 5, expiryDate: bad);
        expect(result.when(ok: (_) => null, failure: (m) => m), 'Enter the expiry as month and year, MM-YYYY (like 12-2027).');
      }
      final long = await shop.stock.applyMovement(
          productId: panadol, movementType: 'adjustment', delta: 5, batchNumber: 'B' * 41, expiryDate: '2027-03-01');
      expect(long.when(ok: (_) => null, failure: (m) => m), 'A batch number can be at most 40 characters.');
      expect(await stockOf(panadol), 0);
    });

    test('each batch shows what is left of it, earliest expiry sold first', () async {
      await receive(10, 'A', '2027-01-31');
      await receive(20, 'B', '2027-06-30');
      await receive(5, 'B', '2027-06-30'); // more of the same batch
      await shop.sell(panadol, 12);
      final batches = await expiry.batches();
      final byNumber = {for (final b in batches) b.batchNumber: b};
      expect(batches, hasLength(2));
      expect(byNumber['A']!.received, 10);
      expect(byNumber['A']!.remaining, 0);
      expect(byNumber['B']!.received, 25);
      expect(byNumber['B']!.remaining, 23);
    });

    test('expiring soon lists batches with stock left that have expired or expire within the warning days', () async {
      final ibuprofen = await shop.addProduct('Ibuprofen', (await shop.db.select(shop.db.categories).getSingle()).id,
          800, 0);
      await receive(10, 'OLD', '2027-01-10'); // expired 5 days ago
      await receive(10, 'SOON', '2027-02-14'); // within 30 days
      await receive(10, 'LATER', '2027-05-01'); // not within 30 days
      final added = await shop.stock.applyMovement(
          productId: ibuprofen, movementType: 'purchase', delta: 4, batchNumber: 'I1', expiryDate: '2027-01-15');
      added.when(ok: (_) {}, failure: (m) => fail(m));

      final soon = await expiry.expiringSoon(withinDays: 30);
      expect([for (final b in soon) '${b.productName} ${b.batchNumber} ${b.remaining}'],
          ['Panadol OLD 10', 'Ibuprofen I1 4', 'Panadol SOON 10']);
      expect(soon.first.isExpiredOn(expiry.today()), isTrue);
      // Good up to and including its expiry date.
      expect(soon[1].isExpiredOn(expiry.today()), isFalse);

      // Sold down to the latest batch only: the old ones are gone from the shelf and from the list.
      await shop.sell(panadol, 20);
      final after = await expiry.expiringSoon(withinDays: 30);
      expect([for (final b in after) '${b.productName} ${b.batchNumber}'], ['Ibuprofen I1']);
    });

    test('changing only the expiry gives all the stock on the shelf the new date, quantity unchanged', () async {
      await receive(10, 'A', '2027-12-31'); // the owner's report: picked a year too late
      await receive(5, null, null); // and some without a date
      expect(await expiry.expiringSoon(withinDays: 30), isEmpty);

      clock.value = clock.value.add(const Duration(minutes: 1));
      final result = await shop.stock
          .redateShelfStock(productId: panadol, expiryDate: '2027-01-31', batchNumber: 'A');
      expect(result.when(ok: (n) => n, failure: (m) => m), 15);
      expect(await stockOf(panadol), 15, reason: 'the quantity does not change');
      final batches = await expiry.batches();
      expect([for (final b in batches) '${b.batchNumber} ${b.expiryDate} ${b.received} ${b.remaining}'],
          ['A 2027-01-31 15 15'], reason: 'the old batch is gone; all 15 now have the new date');
      expect([for (final b in await expiry.expiringSoon(withinDays: 30)) b.remaining], [15]);

      // stock received afterwards is a batch of its own again; selling takes the earliest first
      clock.value = clock.value.add(const Duration(minutes: 5));
      await receive(6, 'B', '2028-06-30');
      await shop.sell(panadol, 4);
      final after = {for (final b in await expiry.batches()) b.batchNumber: b.remaining};
      expect(after, {'A': 11, 'B': 6});
      // both movements are ordinary adjustments that add up to nothing
      final redates = await (shop.db.select(shop.db.stockMovements)
            ..where((m) => m.note.like('Expiry changed to 01-2027%')))
          .get();
      expect([for (final m in redates) m.quantity]..sort(), [-15, 15]);
      expect(redates.every((m) => m.movementType == 'adjustment' && m.expiryDate == '2027-01-31'), isTrue);
    });

    test('changing only the expiry needs stock and a real date', () async {
      final none = await shop.stock.redateShelfStock(productId: panadol, expiryDate: '2027-01-31');
      expect(none.when(ok: (_) => null, failure: (m) => m), contains('no stock'));
      await receive(3, null, null);
      final bad = await shop.stock.redateShelfStock(productId: panadol, expiryDate: '13-2027');
      expect(bad.when(ok: (_) => null, failure: (m) => m), contains('MM-YYYY'));
      expect(await stockOf(panadol), 3);
    });

    test('a disabled or deleted product is not listed', () async {
      await receive(10, 'OLD', '2027-01-10');
      final product = (await shop.products.findById(panadol))!;
      await shop.products.update(product.copyWith(status: 'disabled'));
      expect(await expiry.expiringSoon(withinDays: 30), isEmpty);
    });

    test('writing off an expired batch takes what is left of it off the stock, with a note', () async {
      await receive(10, 'OLD', '2027-01-10');
      await receive(20, 'NEW', '2027-09-30');
      await shop.sell(panadol, 4);
      final old = (await expiry.expiringSoon(withinDays: 30)).single;
      expect(old.remaining, 6);

      final result = await expiry.writeOff(old);
      expect(result.when(ok: (n) => n, failure: (m) => m), 6);
      expect(await stockOf(panadol), 20);
      final last = await (shop.db.select(shop.db.stockMovements)
            ..where((m) => m.productId.equals(panadol))
            ..orderBy([(m) => OrderingTerm.desc(m.localRev)])
            ..limit(1))
          .getSingle();
      expect(last.quantity, -6);
      expect(last.movementType, 'adjustment');
      expect(last.note, 'Expired stock written off (batch OLD, expired 01-2027)');
      expect(await expiry.expiringSoon(withinDays: 30), isEmpty);

      // Twice is refused: nothing of it is left.
      final again = await expiry.writeOff(old);
      expect(again.when(ok: (_) => null, failure: (m) => m), 'Nothing of this batch is left in stock.');
      expect(await stockOf(panadol), 20);
    });

    test('a write-off works out what is left again (a sale since the list was shown is not written off twice)',
        () async {
      await receive(10, 'OLD', '2027-01-10');
      await receive(20, 'NEW', '2027-09-30');
      final shown = (await expiry.expiringSoon(withinDays: 30)).single;
      expect(shown.remaining, 10);
      await shop.sell(panadol, 7);
      final result = await expiry.writeOff(shown);
      expect(result.when(ok: (n) => n, failure: (m) => m), 3);
      expect(await stockOf(panadol), 20);
    });

    test('stock that has not expired is not written off here', () async {
      await receive(10, 'SOON', '2027-02-14');
      final soon = (await expiry.expiringSoon(withinDays: 30)).single;
      final result = await expiry.writeOff(soon);
      expect(result.when(ok: (_) => null, failure: (m) => m), 'Only expired stock can be written off here.');
      expect(await stockOf(panadol), 10);
    });
  });

  group('a till running an older version never wipes chemist fields', () {
    late SyncDevice till;

    setUp(() async {
      till = await SyncDevice.create('PC', FakeShopCloud(), HarnessClock(DateTime.utc(2027, 1, 15, 9)));
      await till.openShop();
    });
    tearDown(() => till.db.close());

    /// [json] as an older till sends it: without the keys it does not know.
    Map<String, dynamic> fromOlderTill(String table, Map<String, dynamic> json) =>
        {...json}..removeWhere((key, _) => chemistPayloadKeys[table]!.contains(key));

    test('products: an edit without the fields keeps them, a payload that carries them changes them', () async {
      final medicine = await till.addCategory('Medicine');
      final id = await till.addProduct('Amoxil', medicine, 2000, 50);
      final product = (await till.products.findById(id))!;
      await till.products.update(product.copyWith(
        prescriptionOnly: true,
        packs: const [ProductPack(name: 'Strip', units: 10, retailPrice: Money(18000))],
      ));
      final row = await (till.db.select(till.db.products)..where((p) => p.id.equals(id))).getSingle();
      expect(row.prescriptionOnly, isTrue);
      expect(row.packs, isNotNull);

      final older = fromOlderTill('products', row.toJson())..['retailPriceCents'] = 2500;
      expect(older.containsKey('packs'), isFalse);
      await syncTableAdapters['products']!.applyPayload(till.db, older);
      final kept = (await till.products.findById(id))!;
      expect(kept.retailPrice, const Money(2500));
      expect(kept.prescriptionOnly, isTrue);
      expect(kept.packs, [const ProductPack(name: 'Strip', units: 10, retailPrice: Money(18000))]);
      expect(kept.stockQty, 50);

      // A till that knows the fields and cleared them is followed.
      await syncTableAdapters['products']!
          .applyPayload(till.db, {...row.toJson(), 'prescriptionOnly': null, 'packs': null});
      final cleared = (await till.products.findById(id))!;
      expect(cleared.prescriptionOnly, isFalse);
      expect(cleared.packs, isEmpty);
    });

    test('a product first seen from an older till simply has no chemist fields', () async {
      final medicine = await till.addCategory('Medicine');
      final id = await till.addProduct('Vitamin C', medicine, 500, 5);
      final json = (await (till.db.select(till.db.products)..where((p) => p.id.equals(id))).getSingle()).toJson();
      const otherId = 'product-from-an-older-till';
      await syncTableAdapters['products']!
          .applyPayload(till.db, fromOlderTill('products', {...json, 'id': otherId, 'sku': 'OLD-1'}));
      final product = (await till.products.findById(otherId))!;
      expect(product.name, 'Vitamin C');
      expect(product.prescriptionOnly, isFalse);
      expect(product.packs, isEmpty);
    });

    test('sales: a change without the prescription keeps it', () async {
      final medicine = await till.addCategory('Medicine');
      final id = await till.addProduct('Amoxil', medicine, 2000, 50);
      final sale = await till.sell(id, 1);
      await (till.db.update(till.db.sales)..where((s) => s.id.equals(sale.id))).write(const SalesCompanion(
        patientName: Value('Jane W.'),
        prescriberName: Value('Dr. Otieno'),
        prescriptionNumber: Value('RX-1001'),
      ));
      final row = await (till.db.select(till.db.sales)..where((s) => s.id.equals(sale.id))).getSingle();
      await syncTableAdapters['sales']!.applyPayload(till.db, fromOlderTill('sales', row.toJson()));
      final kept = await (till.db.select(till.db.sales)..where((s) => s.id.equals(sale.id))).getSingle();
      expect([kept.patientName, kept.prescriberName, kept.prescriptionNumber], ['Jane W.', 'Dr. Otieno', 'RX-1001']);
    });

    test('business settings: the switch stays on when an older till saves the business details', () async {
      final repository = BusinessSettingsRepositoryImpl(till.db, till.db.businessSettingsDao, till.meta, till.clock);
      await repository.updateChemistFeatures(enabled: true, expiryWarningDays: 60);
      final row = await till.db.select(till.db.businessSettings).getSingle();
      final older = fromOlderTill('business_settings', row.toJson())..['businessName'] = 'Afya Chemist';
      await syncTableAdapters['business_settings']!.applyPayload(till.db, older);
      final settings = await repository.get();
      expect(settings.businessName, 'Afya Chemist');
      expect(settings.chemistFeatures, isTrue);
      expect(settings.expiryWarningDays, 60);
    });

    test('2.1.5: the receipt details and the pricing stay when an older till saves the business details', () async {
      final repository = BusinessSettingsRepositoryImpl(till.db, till.db.businessSettingsDao, till.meta, till.clock);
      await repository.updateChemistPricing(autoPrices: false, costFactor: 8000, wholesaleFactor: 12000);
      await repository.update((await repository.get()).copyWith(
        poBox: '123-00100',
        email: 'afya@example.com',
        receiptPaymentType: 'pochi',
        receiptPaymentNumber: '0712345678',
      ));
      final row = await till.db.select(till.db.businessSettings).getSingle();
      final older = fromOlderTill('business_settings', row.toJson())..['businessName'] = 'Afya Chemist';
      for (final key in chemistPayloadKeys['business_settings']!) {
        expect(older.containsKey(key), isFalse, reason: '$key: an older till does not know it');
      }
      await syncTableAdapters['business_settings']!.applyPayload(till.db, older);
      final settings = await repository.get();
      expect(settings.businessName, 'Afya Chemist');
      expect([settings.poBox, settings.email, settings.receiptPaymentType, settings.receiptPaymentNumber],
          ['123-00100', 'afya@example.com', 'pochi', '0712345678']);
      expect([settings.autoPrices, settings.costFactor, settings.wholesaleFactor], [false, 8000, 12000]);
    });

    test('2.1.5: a receipt detail taken away is sent as taken away; one this till never knew is not sent', () async {
      final repository = BusinessSettingsRepositoryImpl(till.db, till.db.businessSettingsDao, till.meta, till.clock);
      Future<Map<String, dynamic>> sent() async {
        final rows = await syncTableAdapters['business_settings']!.pendingRowsJson(till.db, till.id, 0);
        return rows.single;
      }

      // never set: left out, so it cannot wipe what another till set
      await repository.update((await repository.get()).copyWith(businessName: 'Afya'));
      expect((await sent()).containsKey('poBox'), isFalse);
      expect((await sent()).containsKey('email'), isFalse);

      await repository.update((await repository.get()).copyWith(poBox: '55', email: 'a@b.co'));
      expect((await sent())['poBox'], '55');

      // taken away: sent empty, and read back as none
      await repository.update((await repository.get()).copyWith(poBox: null, email: ''));
      expect((await sent())['poBox'], '');
      expect((await sent())['email'], '');
      final settings = await repository.get();
      expect(settings.poBox, isNull);
      expect(settings.email, isNull);
      expect(settings.receiptHeaderLines, isEmpty);
    });

    test('saving the business details on this till never touches the switch', () async {
      final repository = BusinessSettingsRepositoryImpl(till.db, till.db.businessSettingsDao, till.meta, till.clock);
      await repository.updateChemistFeatures(enabled: true, expiryWarningDays: 45);
      final settings = await repository.get();
      // As the business settings form saves: an entity whose chemist fields are at their defaults.
      await repository.update(BusinessSettings(
        businessName: 'Afya Chemist',
        address: settings.address,
        phone: settings.phone,
        receiptFooter: settings.receiptFooter,
        currency: settings.currency,
        paperWidthMm: settings.paperWidthMm,
      ));
      final after = await repository.get();
      expect(after.businessName, 'Afya Chemist');
      expect(after.chemistFeatures, isTrue);
      expect(after.expiryWarningDays, 45);
    });
  });

  group('what a till sends', () {
    late SyncDevice till;

    setUp(() async {
      till = await SyncDevice.create('PC', FakeShopCloud(), HarnessClock(DateTime.utc(2027, 1, 15, 9)));
      await till.openShop();
    });
    tearDown(() => till.db.close());

    Future<Map<String, dynamic>> sent(String table, String id) async =>
        (await syncTableAdapters[table]!.pendingRowsJson(till.db, till.id, 0)).lastWhere((row) => row['id'] == id);

    test('a field it does not know is left out; a value, and a value taken away, are sent', () async {
      final medicine = await till.addCategory('Medicine');
      final id = await till.addProduct('Amoxil', medicine, 2000, 5);
      var payload = await sent('products', id);
      expect(payload.containsKey('prescriptionOnly'), isFalse);
      expect(payload.containsKey('packs'), isFalse);
      expect(payload['name'], 'Amoxil');

      const strip = ProductPack(name: 'Strip', units: 10, retailPrice: Money(18000));
      await till.products.update((await till.products.findById(id))!.copyWith(prescriptionOnly: true, packs: const [strip]));
      payload = await sent('products', id);
      expect(payload['prescriptionOnly'], isTrue);
      expect(ProductPack.listFromColumn(payload['packs'] as String), [strip]);

      await till.products.update((await till.products.findById(id))!.copyWith(prescriptionOnly: false, packs: const []));
      payload = await sent('products', id);
      expect(payload['prescriptionOnly'], isFalse);
      expect(payload['packs'], '[]');
    });

    test('ordinary sales and stock look exactly as before the feature; a batch is sent', () async {
      final medicine = await till.addCategory('Medicine');
      final id = await till.addProduct('Amoxil', medicine, 2000, 5);
      final sale = await till.sell(id, 1);
      expect((await sent('sales', sale.id)).keys, isNot(contains(anyOf('patientName', 'prescriberName', 'prescriptionNumber'))));
      final lines = await syncTableAdapters['sale_items']!.pendingRowsJson(till.db, till.id, 0);
      expect(lines.single.keys, isNot(contains(anyOf('packName', 'packUnits'))));
      final moves = await syncTableAdapters['stock_movements']!.pendingRowsJson(till.db, till.id, 0);
      expect(moves.every((m) => !m.containsKey('batchNumber') && !m.containsKey('expiryDate')), isTrue);
      final added = await till.stock.applyMovement(
          productId: id, movementType: 'purchase', delta: 3, batchNumber: 'B7', expiryDate: '2027-08-31');
      added.when(ok: (_) {}, failure: (m) => fail(m));
      final batch = (await syncTableAdapters['stock_movements']!.pendingRowsJson(till.db, till.id, 0)).last;
      expect([batch['batchNumber'], batch['expiryDate']], ['B7', '2027-08-31']);
      final settings = await syncTableAdapters['business_settings']!.pendingRowsJson(till.db, till.id, 0);
      expect(settings.every((s) => !s.containsKey('chemistFeatures') && !s.containsKey('expiryWarningDays')), isTrue);
    });

    test('a price change leaves fields the till does not know as not known', () async {
      final medicine = await till.addCategory('Medicine');
      final id = await till.addProduct('Amoxil', medicine, 2000, 5);
      await till.setPrice(id, 2500);
      final row = await (till.db.select(till.db.products)..where((p) => p.id.equals(id))).getSingle();
      expect(row.retailPriceCents, 2500);
      expect(row.prescriptionOnly, isNull);
      expect(row.packs, isNull);
      expect((await sent('products', id)).containsKey('prescriptionOnly'), isFalse);
    });
  });

  group('a till that ran an older version while others used the features', () {
    late FakeShopCloud cloud;
    late HarnessClock clock;
    late SyncDevice first;
    late SyncDevice late_;
    late String amoxil;
    const strip = ProductPack(name: 'Strip', units: 10, retailPrice: Money(18000));

    setUp(() async {
      clock = HarnessClock(DateTime.utc(2027, 1, 15, 9));
      cloud = FakeShopCloud(now: clock.now);
      first = await SyncDevice.create('PC', cloud, clock);
      await first.openShop();
      amoxil = await first.addProduct('Amoxil', await first.addCategory('Medicine'), 2000, 10);
      await first.syncWithCloud();
      late_ = await SyncDevice.create('Laptop', cloud, clock);
      await late_.join();

      // The first till turns the features on and uses them while the laptop still runs an older version.
      clock.value = clock.value.add(const Duration(minutes: 5));
      await BusinessSettingsRepositoryImpl(first.db, first.db.businessSettingsDao, first.meta, clock)
          .updateChemistFeatures(enabled: true, expiryWarningDays: 60);
      await first.products.update((await first.products.findById(amoxil))!.copyWith(prescriptionOnly: true, packs: const [strip]));
      final received = await first.stock.applyMovement(
          productId: amoxil, movementType: 'purchase', delta: 20, batchNumber: 'AMX9', expiryDate: '2027-06-30');
      received.when(ok: (_) {}, failure: (m) => fail(m));
      await first.syncWithCloud();
      await late_.syncWithCloud();
      // What the older version did with all of that: dropped the fields it did not know, and never asked the shop.
      await late_.db.applyingShopChanges(() => late_.db.keepingUpdatedAt(() async {
            await late_.db.customStatement('UPDATE products SET prescription_only = NULL, packs = NULL');
            await late_.db.customStatement('UPDATE stock_movements SET batch_number = NULL, expiry_date = NULL');
            await late_.db.customStatement('UPDATE business_settings SET chemist_features = NULL, expiry_warning_days = NULL');
          }));
      await late_.db.customStatement("DELETE FROM local_safety_state WHERE id = 'chemist_fields_filled'");
      clock.value = clock.value.add(const Duration(minutes: 5));
    });
    tearDown(() async {
      await first.db.close();
      await late_.db.close();
    });

    test('once updated, a price change on it keeps the shop\'s values everywhere', () async {
      await late_.setPrice(amoxil, 2600);
      await late_.sync.pushLocalChanges(syncDeviceBaseUrl, 'device-key');
      final held = cloud.latest('products', amoxil)!;
      expect(held['retailPriceCents'], 2600);
      expect(held['prescriptionOnly'], isTrue);
      expect(held['packs'], isNotNull);
      await first.syncWithCloud();
      final onFirst = (await first.products.findById(amoxil))!;
      expect(onFirst.retailPrice, const Money(2600));
      expect(onFirst.prescriptionOnly, isTrue);
      expect(onFirst.packs, [strip]);
    });

    test('it fills in what it missed from the shop, once, without sending anything back', () async {
      final before = await (late_.db.select(late_.db.products)..where((p) => p.id.equals(amoxil))).getSingle();
      await late_.syncWithCloud();
      final after = await (late_.db.select(late_.db.products)..where((p) => p.id.equals(amoxil))).getSingle();
      expect(after.prescriptionOnly, isTrue);
      expect(ProductPack.listFromColumn(after.packs), [strip]);
      expect([after.updatedAt, after.localRev, after.createdByDeviceId], [before.updatedAt, before.localRev, before.createdByDeviceId]);
      final settings =
          await BusinessSettingsRepositoryImpl(late_.db, late_.db.businessSettingsDao, late_.meta, clock).get();
      expect(settings.chemistFeatures, isTrue);
      expect(settings.expiryWarningDays, 60);
      final batches = await ExpiryService(late_.db, late_.stock, clock).batches();
      expect([for (final b in batches) '${b.batchNumber} ${b.expiryDate} ${b.remaining}'], ['AMX9 2027-06-30 20']);
      expect(await late_.waiting(), 0, reason: 'filling in is not an edit of its own');

      // Once only: a value taken away later on this till is not put back by asking again.
      await late_.products.update((await late_.products.findById(amoxil))!.copyWith(prescriptionOnly: false));
      await late_.syncWithCloud();
      expect((await late_.products.findById(amoxil))!.prescriptionOnly, isFalse);
    });

    test('2.1.5: a till that had already asked once asks again for the new business settings fields', () async {
      await first.syncWithCloud();
      await late_.syncWithCloud();
      await BusinessSettingsRepositoryImpl(first.db, first.db.businessSettingsDao, first.meta, clock)
          .updateChemistPricing(autoPrices: false, costFactor: 8000, wholesaleFactor: 12000);
      clock.value = clock.value.add(const Duration(minutes: 1));
      final firstSettings = BusinessSettingsRepositoryImpl(first.db, first.db.businessSettingsDao, first.meta, clock);
      await firstSettings.update((await firstSettings.get()).copyWith(poBox: '42-00200'));
      await first.syncWithCloud();
      await late_.syncWithCloud();
      // As 2.1.4 left the laptop: it pulled them and dropped what it did not know, and had already asked once.
      await late_.db.applyingShopChanges(() => late_.db.keepingUpdatedAt(() => late_.db.customStatement(
          'UPDATE business_settings SET po_box = NULL, auto_prices = NULL, cost_factor = NULL, wholesale_factor = NULL')));
      await late_.db.customStatement("DELETE FROM local_safety_state WHERE id = 'business_fields_filled_2_1_5'");
      expect(
          (await late_.db.customSelect("SELECT 1 FROM local_safety_state WHERE id = 'chemist_fields_filled'").get()),
          isNotEmpty);

      await late_.syncWithCloud();
      final settings =
          await BusinessSettingsRepositoryImpl(late_.db, late_.db.businessSettingsDao, late_.meta, clock).get();
      expect(settings.poBox, '42-00200');
      expect([settings.autoPrices, settings.costFactor, settings.wholesaleFactor], [false, 8000, 12000]);
      expect(await late_.waiting(), 0, reason: 'filling in is not an edit of its own');
    });

    test('a shop server that cannot answer yet is asked again on the next sync', () async {
      cloud.answersChemistFields = false;
      await late_.syncWithCloud();
      expect((await late_.products.findById(amoxil))!.prescriptionOnly, isFalse);
      cloud.answersChemistFields = true;
      await late_.syncWithCloud();
      expect((await late_.products.findById(amoxil))!.prescriptionOnly, isTrue);
    });

    test('it never writes over a value it has', () async {
      await late_.db.applyingShopChanges(() => late_.db.keepingUpdatedAt(
          () => late_.db.customStatement('UPDATE products SET prescription_only = 0 WHERE id = ?', [amoxil])));
      await late_.syncWithCloud();
      expect((await late_.products.findById(amoxil))!.prescriptionOnly, isFalse);
      expect((await late_.products.findById(amoxil))!.packs, [strip]);
    });
  });

  test('two up-to-date tills share packs, prescription marks, batches and the switch through the shop', () async {
    final clock = HarnessClock(DateTime.utc(2027, 1, 15, 9));
    final cloud = FakeShopCloud(now: clock.now);
    final first = await SyncDevice.create('PC', cloud, clock);
    await first.openShop();
    final medicine = await first.addCategory('Medicine');
    final id = await first.addProduct('Amoxil', medicine, 2000, 0);
    final product = (await first.products.findById(id))!;
    await first.products.update(product.copyWith(
      prescriptionOnly: true,
      packs: const [ProductPack(name: 'Strip', units: 10, retailPrice: Money(18000))],
    ));
    final received = await first.stock.applyMovement(
        productId: id, movementType: 'purchase', delta: 30, batchNumber: 'AMX7', expiryDate: '2027-04-30');
    received.when(ok: (_) {}, failure: (m) => fail(m));
    await BusinessSettingsRepositoryImpl(first.db, first.db.businessSettingsDao, first.meta, clock)
        .updateChemistFeatures(enabled: true, expiryWarningDays: 120);
    await first.syncWithCloud();

    final second = await SyncDevice.create('Laptop', cloud, clock);
    await second.join();
    final copy = (await second.products.findById(id))!;
    expect(copy.prescriptionOnly, isTrue);
    expect(copy.packs, [const ProductPack(name: 'Strip', units: 10, retailPrice: Money(18000))]);
    expect(copy.stockQty, 30);
    final batches = await ExpiryService(second.db, second.stock, clock).batches();
    expect([for (final b in batches) '${b.batchNumber} ${b.expiryDate} ${b.remaining}'], ['AMX7 2027-04-30 30']);
    final settings =
        await BusinessSettingsRepositoryImpl(second.db, second.db.businessSettingsDao, second.meta, clock).get();
    expect(settings.chemistFeatures, isTrue);
    expect(settings.expiryWarningDays, 120);

    // And over the LAN.
    final third = await SyncDevice.create('Tablet', FakeShopCloud(now: clock.now), clock);
    await third.takeOverLan(first);
    final lanCopy = (await third.products.findById(id))!;
    expect(lanCopy.prescriptionOnly, isTrue);
    expect(lanCopy.packs, hasLength(1));

    await first.db.close();
    await second.db.close();
    await third.db.close();
  });
}
