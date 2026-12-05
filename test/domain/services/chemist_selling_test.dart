import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/utils/id_generator.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/local/sync_metadata.dart';
import 'package:nexapos_mobile/data/repositories/business_settings_repository_impl.dart';
import 'package:nexapos_mobile/domain/entities/cart_item.dart';
import 'package:nexapos_mobile/domain/entities/prescription.dart';
import 'package:nexapos_mobile/domain/entities/product.dart';
import 'package:nexapos_mobile/domain/entities/sale.dart';
import 'package:nexapos_mobile/domain/services/product_service.dart';
import 'package:nexapos_mobile/domain/services/refund_service.dart';

import '../../support/shop_harness.dart';

/// Chemist features (1.0.100) at the till: selling a medicine by the pack (stock counted in single units, a pack's cost
/// its units' cost) and prescription-only medicines (the sale records the prescription; the Prescription register lists
/// it) - and products saved with them.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late ShopHarness h;
  late String panadol;
  late String amoxil;

  const strip = ProductPack(name: 'Strip', units: 10, retailPrice: Money(4500), wholesalePrice: Money(4000));
  const box = ProductPack(name: 'Box', units: 100, retailPrice: Money(40000));
  const rx = Prescription(patientName: 'Mama Njeri', prescriberName: 'Dr Otieno', prescriptionNumber: 'RX-0042');

  Future<String> seed(String name, {required int stock, bool prescriptionOnly = false, List<ProductPack> packs = const []}) async {
    final id = await h.products.create(Product(
      id: '',
      sku: 'SKU-$name',
      name: name,
      categoryId: (await h.products.findById(h.widgetId))!.categoryId,
      retailPrice: const Money(500),
      wholesalePrice: const Money(450),
      costPrice: const Money(300),
      stockQty: 0,
      reorderLevel: 2,
      status: 'active',
      prescriptionOnly: prescriptionOnly,
      packs: packs,
    ));
    if (stock > 0) await h.stock.applyMovement(productId: id, movementType: 'purchase', delta: stock);
    return id;
  }

  CartItem tablets(String productId, int quantity, {String name = 'Panadol'}) => CartItem(
        productId: productId,
        name: name,
        unitPrice: const Money(500),
        costPrice: const Money(300),
        quantity: quantity,
      );

  CartItem packOf(String productId, ProductPack pack, int quantity, {String name = 'Panadol'}) => CartItem(
        productId: productId,
        name: name,
        unitPrice: pack.retailPrice,
        costPrice: Money(300 * pack.units),
        quantity: quantity,
        retailPrice: pack.retailPrice,
        wholesalePrice: pack.wholesalePrice,
        packName: pack.name,
        packUnits: pack.units,
      );

  Future<void> chemistFeatures(bool on) =>
      BusinessSettingsRepositoryImpl(h.db, h.db.businessSettingsDao, SyncMetadataService(h.db), h.clock)
          .updateChemistFeatures(enabled: on, expiryWarningDays: 90);

  Future<String> failureOf(Future<dynamic> result) async {
    final r = await result;
    return r.when(ok: (_) => throw StateError('expected a refusal'), failure: (String m) => m) as String;
  }

  Future<Sale> sellWith(List<CartItem> cart, {Prescription? prescription}) async {
    final result = await h.checkout.checkout(
      cart: cart,
      discount: const Money.zero(),
      saleType: 'retail',
      paymentMethod: 'cash',
      userId: h.cashier.id,
      prescription: prescription,
    );
    return result.when(ok: (s) => s, failure: (m) => throw StateError(m));
  }

  setUp(() async {
    h = await ShopHarness.create();
    panadol = await seed('Panadol', stock: 250, packs: const [strip, box]);
    amoxil = await seed('Amoxil', stock: 40, prescriptionOnly: true);
  });

  tearDown(() => h.close());

  group('selling by the pack', () {
    test('a pack takes its single units off the shelf, at the pack price, costing its units', () async {
      final sale = await sellWith([packOf(panadol, strip, 2), tablets(panadol, 5)]);
      expect(sale.total, const Money(2 * 4500 + 5 * 500));
      expect(await h.stockOf(panadol), 250 - 20 - 5);

      final lines = await h.saleItems.forSale(sale.id);
      expect(lines, hasLength(2));
      final stripLine = lines.firstWhere((l) => l.packName == 'Strip');
      expect(stripLine.packUnits, 10);
      expect(stripLine.quantity, 2);
      expect(stripLine.unitPrice, const Money(4500));
      expect(stripLine.costPrice, const Money(3000), reason: 'a strip costs its 10 tablets');
      expect(stripLine.units, 20);
      expect(stripLine.displayName, 'Panadol Strip (10)');
      final single = lines.firstWhere((l) => l.packName == null);
      expect(single.packUnits, isNull);
      expect(single.costPrice, const Money(300));

      final day = await h.reports.reportForRange(DateTime(2026, 11, 16), DateTime(2026, 11, 17));
      expect(day.grossProfitTotal, const Money(11500 - (2 * 3000 + 5 * 300)));
      final names = day.sales.single.itemNames!;
      expect(names, contains('Panadol Strip (10) x2'));
      expect(names, contains('Panadol x5'));
    });

    test('the stock check counts every line of a medicine in single units', () async {
      final low = await seed('Brufen', stock: 25, packs: const [strip]);
      final message = await failureOf(h.checkout.checkout(
        cart: [packOf(low, strip, 2, name: 'Brufen'), tablets(low, 6, name: 'Brufen')],
        discount: const Money.zero(),
        saleType: 'retail',
        paymentMethod: 'cash',
        userId: h.cashier.id,
      ));
      expect(message, 'Only 25 Brufen in stock - this sale needs 26 (a pack counts as its single units).');
      expect(await h.stockOf(low), 25);
      await sellWith([packOf(low, strip, 2, name: 'Brufen'), tablets(low, 5, name: 'Brufen')]);
      expect(await h.stockOf(low), 0);
    });

    test('lines of the same pack are one line; a strip and single tablets stay two', () async {
      final sale = await sellWith([packOf(panadol, strip, 1), tablets(panadol, 2), packOf(panadol, strip, 2)]);
      final lines = await h.saleItems.forSale(sale.id);
      expect(lines, hasLength(2));
      expect(lines.firstWhere((l) => l.packName == 'Strip').quantity, 3);
      expect(await h.stockOf(panadol), 250 - 30 - 2);
    });

    test('a pack changed or taken away since it went into the cart is not sold', () async {
      final product = (await h.products.findById(panadol))!;
      await h.products.update(product.copyWith(packs: const [ProductPack(name: 'Strip', units: 12, retailPrice: Money(5000))]));
      expect(
        await failureOf(h.checkout.checkout(
          cart: [packOf(panadol, strip, 1)],
          discount: const Money.zero(),
          saleType: 'retail',
          paymentMethod: 'cash',
          userId: h.cashier.id,
        )),
        'Panadol is no longer sold by the Strip as it was in this sale. Take it out of the sale and add it again.',
      );
      expect(
        await failureOf(h.checkout.checkout(
          cart: [packOf(panadol, box, 1)],
          discount: const Money.zero(),
          saleType: 'retail',
          paymentMethod: 'cash',
          userId: h.cashier.id,
        )),
        contains('no longer sold by the Box'),
      );
      expect(await h.stockOf(panadol), 250);
    });

    test('an M-Pesa sale not paid gives the units of its packs back; its lines come back as packs', () async {
      final begun = await h.checkout.beginPaystackSale(
        cart: [packOf(panadol, box, 1), tablets(panadol, 3)],
        discount: const Money.zero(),
        saleType: 'retail',
        userId: h.cashier.id,
        saleNumber: await h.checkout.generateSaleNumber(),
        paystackReference: 'REF-1',
      );
      final sale = begun.when(ok: (s) => s, failure: (m) => throw StateError(m));
      expect(await h.stockOf(panadol), 250 - 103);

      final again = await h.checkout.cartItemsForSale(sale.id);
      final boxLine = again.firstWhere((l) => l.packName == 'Box');
      expect(boxLine.packUnits, 100);
      expect(boxLine.units, 100);

      await h.checkout.cancelPaystackSale(sale.id);
      expect(await h.stockOf(panadol), 250);
    });

    test('a refund of packs gives back packs: their units go back on the shelf', () async {
      final sale = await sellWith([packOf(panadol, strip, 2)]);
      final stripLine = (await h.saleItems.forSale(sale.id)).single;
      final refund = await h.mustRefund(sale, [RefundChoice(itemId: stripLine.id, quantity: 1)]);
      expect(await h.stockOf(panadol), 250 - 20 + 10);
      final back = (await h.saleItems.forSale(refund.id)).single;
      expect(back.quantity, -1);
      expect(back.packName, 'Strip');
      expect(back.packUnits, 10);
      expect(back.lineTotal, const Money(-4500));
      final day = await h.reports.reportForRange(DateTime(2026, 11, 16), DateTime(2026, 11, 17));
      expect(day.refunds.single.itemNames, 'Panadol Strip (10) x1');
    });
  });

  group('prescription-only medicines', () {
    test('with Chemist features off, a prescription-only medicine sells as before', () async {
      final sale = await sellWith([tablets(amoxil, 1, name: 'Amoxil')]);
      expect(sale.hasPrescription, isFalse);
      expect(await h.checkout.prescriptionOnlyIn([tablets(amoxil, 1, name: 'Amoxil')]), isNull);
    });

    test('with them on, it needs the patient, the prescriber and the prescription number', () async {
      await chemistFeatures(true);
      final cart = [tablets(panadol, 2), tablets(amoxil, 1, name: 'Amoxil')];
      expect(await h.checkout.prescriptionOnlyIn(cart), 'Amoxil');
      expect(await h.checkout.prescriptionOnlyIn([tablets(panadol, 2)]), isNull);

      Future<String> refused(Prescription? given) => failureOf(h.checkout.checkout(
            cart: cart,
            discount: const Money.zero(),
            saleType: 'retail',
            paymentMethod: 'cash',
            userId: h.cashier.id,
            prescription: given,
          ));
      expect(await refused(null),
          'Amoxil is a prescription-only medicine: enter the patient, the prescriber and the prescription number.');
      expect(await refused(const Prescription(patientName: ' ', prescriberName: '', prescriptionNumber: '')),
          'Amoxil is a prescription-only medicine: enter the patient, the prescriber and the prescription number.');
      expect(await refused(const Prescription(patientName: 'Mama Njeri', prescriberName: 'Dr Otieno', prescriptionNumber: ' ')),
          "Enter the patient's name, the prescriber and the prescription number.");
      expect(
          await refused(
              Prescription(patientName: 'x' * 101, prescriberName: 'Dr Otieno', prescriptionNumber: 'RX-1')),
          'Keep each prescription detail to 100 characters or fewer.');
      expect(await h.stockOf(amoxil), 40, reason: 'nothing was sold');

      // an online payment checks it before the customer is asked to pay
      final preview = await h.checkout.previewTotals(cart, const Money.zero(), forSale: true);
      expect(preview.isOk, isFalse);
      expect((await h.checkout.previewTotals(cart, const Money.zero())).isOk, isTrue,
          reason: 'the cart total shows before the prescription is asked for');
      expect((await h.checkout.previewTotals(cart, const Money.zero(), forSale: true, prescription: rx)).isOk, isTrue);

      final sale = await sellWith(cart,
          prescription: const Prescription(
              patientName: '  Mama Njeri ', prescriberName: 'Dr Otieno ', prescriptionNumber: ' RX-0042'));
      final stored = (await h.sales.findById(sale.id))!;
      expect(stored.patientName, 'Mama Njeri');
      expect(stored.prescriberName, 'Dr Otieno');
      expect(stored.prescriptionNumber, 'RX-0042');
      expect(await h.stockOf(amoxil), 39);
    });

    test('an M-Pesa sale records the prescription too, and is refused without it', () async {
      await chemistFeatures(true);
      final cart = [tablets(amoxil, 2, name: 'Amoxil')];
      Future<dynamic> begin(Prescription? given) async => h.checkout.beginPaystackSale(
            cart: cart,
            discount: const Money.zero(),
            saleType: 'retail',
            userId: h.cashier.id,
            saleNumber: await h.checkout.generateSaleNumber(),
            paystackReference: 'REF-RX',
            prescription: given,
          );
      expect(await failureOf(begin(null)), contains('prescription-only'));
      final begun = await h.checkout.beginPaystackSale(
        cart: cart,
        discount: const Money.zero(),
        saleType: 'retail',
        userId: h.cashier.id,
        saleNumber: await h.checkout.generateSaleNumber(),
        paystackReference: 'REF-RX',
        prescription: rx,
      );
      final sale = begun.when(ok: (s) => s, failure: (m) => throw StateError(m));
      expect((await h.sales.findById(sale.id))!.prescriptionNumber, 'RX-0042');
    });

    test('the Prescription register lists the sales that went through on a prescription, oldest first', () async {
      await chemistFeatures(true);
      final first = await sellWith([tablets(amoxil, 1, name: 'Amoxil'), packOf(panadol, strip, 1)], prescription: rx);
      h.clock.value = h.clock.value.add(const Duration(minutes: 5));
      await sellWith([tablets(panadol, 1)]); // no prescription: not listed
      h.clock.value = h.clock.value.add(const Duration(minutes: 5));
      final second = await sellWith([tablets(amoxil, 2, name: 'Amoxil')],
          prescription: const Prescription(patientName: 'Baraka', prescriberName: 'Clinic B', prescriptionNumber: 'RX-7'));
      // waiting for its M-Pesa payment, then cancelled: never listed
      final pending = await h.checkout.beginPaystackSale(
        cart: [tablets(amoxil, 1, name: 'Amoxil')],
        discount: const Money.zero(),
        saleType: 'retail',
        userId: h.cashier.id,
        saleNumber: await h.checkout.generateSaleNumber(),
        paystackReference: 'REF-2',
        prescription: rx,
      );
      final pendingSale = pending.when(ok: (s) => s, failure: (m) => throw StateError(m));
      expect((await h.reports.prescriptionRegister(DateTime(2026, 11, 16), DateTime(2026, 11, 17))).map((r) => r.saleId),
          [first.id, second.id]);
      await h.checkout.cancelPaystackSale(pendingSale.id);

      final secondLine = (await h.saleItems.forSale(second.id)).single;
      await h.mustRefund(second, [RefundChoice(itemId: secondLine.id, quantity: 1)]);

      final rows = await h.reports.prescriptionRegister(DateTime(2026, 11, 16), DateTime(2026, 11, 17));
      expect(rows.map((r) => r.saleId), [first.id, second.id], reason: 'a refund is never listed itself');
      expect(rows[0].patientName, 'Mama Njeri');
      expect(rows[0].prescriberName, 'Dr Otieno');
      expect(rows[0].prescriptionNumber, 'RX-0042');
      expect(rows[0].itemNames, allOf(contains('Amoxil x1'), contains('Panadol Strip (10) x1')));
      expect(rows[0].cashierName, 'Cashier');
      expect(rows[0].refundNote, '');
      expect(rows[1].refundNote, 'Part refunded');

      expect(await h.reports.prescriptionRegister(DateTime(2026, 11, 17), DateTime(2026, 11, 18)), isEmpty);
    });
  });

  group('products with Chemist features', () {
    late ProductService service;
    late String categoryId;

    setUp(() async {
      service = ProductService(h.products, h.stock, UuidIdGenerator());
      categoryId = (await h.products.findById(h.widgetId))!.categoryId;
    });

    test('packs are checked before they are saved', () {
      expect(packsProblem(const [strip, box]), isNull);
      expect(packsProblem(const [ProductPack(name: ' ', units: 10, retailPrice: Money(100))]), contains('name'));
      expect(packsProblem(const [ProductPack(name: 'Strip', units: 1, retailPrice: Money(100))]), contains('between 2'));
      expect(packsProblem(const [ProductPack(name: 'Strip', units: 10, retailPrice: Money.zero())]),
          'Enter a price for the Strip.');
      expect(packsProblem(const [strip, ProductPack(name: 'strip ', units: 12, retailPrice: Money(100))]),
          contains('Two packs are called'));
      expect(packsProblem(List.filled(7, strip)), contains('at most 6'));
    });

    test('a new medicine keeps its packs, its prescription-only mark and its opening batch', () async {
      final created = await service.create(
        name: 'Augmentin',
        categoryId: categoryId,
        retailPrice: const Money(2000),
        wholesalePrice: const Money.zero(),
        costPrice: const Money(1200),
        initialStockQty: 60,
        prescriptionOnly: true,
        packs: const [ProductPack(name: ' Strip ', units: 6, retailPrice: Money(11000))],
        openingBatchNumber: 'BN-77',
        openingExpiryDate: '2027-03-31',
      );
      final product = created.when(ok: (p) => p, failure: (m) => throw StateError(m));
      expect(product.prescriptionOnly, isTrue);
      expect(product.packs, const [ProductPack(name: 'Strip', units: 6, retailPrice: Money(11000))]);
      expect(product.stockQty, 60);
      final movement = await (h.db.select(h.db.stockMovements)..where((m) => m.productId.equals(product.id))).getSingle();
      expect(movement.batchNumber, 'BN-77');
      expect(movement.expiryDate, '2027-03-31');

      final badDate = await service.create(
        name: 'Other',
        categoryId: categoryId,
        retailPrice: const Money(2000),
        wholesalePrice: const Money.zero(),
        costPrice: const Money(1200),
        initialStockQty: 1,
        openingExpiryDate: '2027-02-30',
      );
      expect(badDate.isOk, isFalse);
    });

    test('saving a product without the chemist fields leaves them as they are; an empty list takes the packs away',
        () async {
      Future<Product> save({List<ProductPack>? packs, bool? prescriptionOnly}) async => (await service.update(
            id: amoxil,
            name: 'Amoxil',
            categoryId: categoryId,
            retailPrice: const Money(600),
            wholesalePrice: const Money.zero(),
            costPrice: const Money(300),
            reorderLevel: 2,
            packs: packs,
            prescriptionOnly: prescriptionOnly,
          ))
              .when(ok: (p) => p, failure: (m) => throw StateError(m));
      await save(packs: const [strip]);
      await save(); // the switch is off on this till: the form does not show them
      var stored = (await h.products.findById(amoxil))!;
      expect(stored.packs, const [strip]);
      expect(stored.prescriptionOnly, isTrue);
      expect(stored.retailPrice, const Money(600));

      await save(packs: const [], prescriptionOnly: false);
      stored = (await h.products.findById(amoxil))!;
      expect(stored.packs, isEmpty);
      expect(stored.prescriptionOnly, isFalse);
    });
  });
}
