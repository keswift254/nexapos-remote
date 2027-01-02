import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/core/utils/clock.dart';
import 'package:nexapos_mobile/core/utils/id_generator.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/local/database.dart' hide Category, Product, Sale, User;
import 'package:nexapos_mobile/data/local/sync_metadata.dart';
import 'package:nexapos_mobile/data/repositories/business_settings_repository_impl.dart';
import 'package:nexapos_mobile/data/repositories/category_repository_impl.dart';
import 'package:nexapos_mobile/data/repositories/product_repository_impl.dart';
import 'package:nexapos_mobile/data/repositories/user_repository_impl.dart';
import 'package:nexapos_mobile/domain/entities/category.dart';
import 'package:nexapos_mobile/domain/entities/paystack_credentials.dart';
import 'package:nexapos_mobile/domain/entities/product.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/services/auth_service.dart';
import 'package:nexapos_mobile/domain/services/paystack_credentials_service.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/domain/services/stock_service.dart';
import 'package:nexapos_mobile/features/dashboard/dashboard_screen.dart' show expiryAlertProvider;
import 'package:nexapos_mobile/features/products/expiring_soon_screen.dart';
import 'package:nexapos_mobile/features/products/expiry_date_field.dart';
import 'package:nexapos_mobile/domain/services/category_service.dart' show commonMedicineCategories;
import 'package:nexapos_mobile/features/products/product_form_sheet.dart';
import 'package:nexapos_mobile/features/products/stock_adjustment_sheet.dart';
import 'package:nexapos_mobile/features/settings/chemist_settings_screen.dart';

/// Chemist features (1.0.100) screens on a real (in-memory) database: the switch in Settings, the Expiring soon list
/// with its write-off, and the product form and Adjust stock with their chemist fields - shown only while the switch is on.
/// This device is in no shop, so the settings screens save without asking a shop server (2.1.29: a joined device asks
/// the server whether it is the main device first - see shop_settings_main_device_test.dart).
class _NoShopConnection implements PaystackCredentialsService {
  @override
  Future<PaystackCredentials> load() async =>
      const PaystackCredentials(baseUrl: '', apiKey: '', currency: 'KES', defaultEmail: '');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends SessionNotifier {
  _Session(this.user);
  final User user;
  @override
  User? build() => user;
}

class _Clock implements Clock {
  @override
  DateTime now() => DateTime(2026, 12, 5, 10).toUtc();
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late ProductRepositoryImpl products;
  late StockService stock;
  late String categoryId;
  late User owner;

  Future<void> setUpShop(WidgetTester tester, {required bool chemistOn}) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final meta = SyncMetadataService(db);
    final clock = _Clock();
    final ids = UuidIdGenerator();
    products = ProductRepositoryImpl(db, db.productsDao, meta, clock, ids);
    stock = StockService(db, db.productsDao, db.stockMovementsDao, meta, clock, ids);
    await tester.runAsync(() async {
      categoryId = ids.newId();
      await CategoryRepositoryImpl(db, db.categoriesDao, meta, clock, ids)
          .create(Category(id: categoryId, name: 'Medicines', status: 'active'));
      await BusinessSettingsRepositoryImpl(db, db.businessSettingsDao, meta, clock)
          .updateChemistFeatures(enabled: chemistOn, expiryWarningDays: 90);
      // the signed-in administrator is a real user of the shop (stock movements record who made them)
      owner = (await AuthService(UserRepositoryImpl(db, db.usersDao, meta, clock, ids), ids).createUser(
        name: 'Owner',
        username: 'owner',
        password: 'long-password',
        role: UserRole.admin,
      ))
          .when(ok: (u) => u, failure: (m) => throw StateError(m));
    });
    container = ProviderContainer(overrides: [
      sessionProvider.overrideWith(() => _Session(owner)),
      appDatabaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(clock),
      paystackCredentialsServiceProvider.overrideWithValue(_NoShopConnection()),
    ]);
    addTearDown(container.dispose);
  }

  Future<String> seed(WidgetTester tester, String name, {List<ProductPack> packs = const []}) async =>
      (await tester.runAsync(() => products.create(Product(
            id: '',
            sku: 'SKU-$name',
            name: name,
            categoryId: categoryId,
            retailPrice: const Money(500),
            wholesalePrice: const Money(500),
            costPrice: const Money(300),
            stockQty: 0,
            reorderLevel: 2,
            status: 'active',
            packs: packs,
          ))))!;

  Future<void> receive(WidgetTester tester, String productId, int quantity, {String? batch, String? expiry}) =>
      tester.runAsync(() => stock.applyMovement(
            productId: productId,
            movementType: 'purchase',
            delta: quantity,
            batchNumber: batch,
            expiryDate: expiry,
          ));

  Future<void> show(WidgetTester tester, Widget screen) async {
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: MaterialApp(home: screen)));
    await tester.pumpAndSettle();
  }

  /// [page] opened on top of a home page, as the app opens these sheets (they close themselves once saved).
  Future<void> open(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => Scaffold(body: page))),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  /// The text in the field with [key].
  String fieldText(WidgetTester tester, String key) => tester
      .widget<EditableText>(find.descendant(of: find.byKey(Key(key)), matching: find.byType(EditableText)))
      .controller
      .text;

  Future<Product> stored(WidgetTester tester, String id) async => (await tester.runAsync(() => products.findById(id)))!;

  group('Settings > Chemist features', () {
    testWidgets('saving an already enabled shop adds missing medicine categories', (tester) async {
      await setUpShop(tester, chemistOn: true);
      await show(tester, const ChemistSettingsScreen());
      expect((await tester.runAsync(() => db.select(db.categories).get()))!
          .map((category) => category.name), isNot(containsAll(commonMedicineCategories)));
      await tester.ensureVisible(find.byKey(const Key('chemist-save')));
      await tester.tap(find.byKey(const Key('chemist-save')));
      await tester.pumpAndSettle();
      final names = (await tester.runAsync(() => db.select(db.categories).get()))!
          .map((category) => category.name)
          .toList();
      expect(names, containsAll(commonMedicineCategories));
    });

    testWidgets('an administrator turns them on for the shop, with the warning days', (tester) async {
      await setUpShop(tester, chemistOn: false);
      await show(tester, const ChemistSettingsScreen());
      expect(tester.widget<SwitchListTile>(find.byKey(const Key('chemist-switch'))).value, isFalse);

      await tester.tap(find.byKey(const Key('chemist-switch')));
      await tester.enterText(find.byKey(const Key('chemist-warning-days')), '3');
      await tester.tap(find.byKey(const Key('chemist-save')));
      await tester.pumpAndSettle();
      expect(find.text('Choose between 7 and 365 days.'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('chemist-warning-days')), '60');
      await tester.tap(find.byKey(const Key('chemist-save')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Chemist features are on for this shop.'), findsOneWidget);
      final row = (await tester.runAsync(() => db.select(db.businessSettings).getSingle()))!;
      expect(row.chemistFeatures, isTrue);
      expect(row.expiryWarningDays, 60);

      // 2.1.14: the usual medicine categories came with it - each once
      Future<List<String>> names() async =>
          (await tester.runAsync(() => db.select(db.categories).get()))!.map((c) => c.name).toList();
      expect(await names(), containsAll(commonMedicineCategories));
      final count = (await names()).length;
      await tester.tap(find.byKey(const Key('chemist-add-categories')));
      await tester.pumpAndSettle();
      expect(find.text('The shop already has every one of the usual medicine categories.'), findsOneWidget);
      expect((await names()).length, count, reason: 'nothing is added twice');
    });

    testWidgets('2.1.5: the price factors and the fill-in switch are saved for the shop', (tester) async {
      await setUpShop(tester, chemistOn: true);
      await show(tester, const ChemistSettingsScreen());
      expect(tester.widget<SwitchListTile>(find.byKey(const Key('chemist-auto-prices'))).value, isTrue);
      expect(fieldText(tester, 'chemist-cost-factor'), '0.75');
      expect(fieldText(tester, 'chemist-wholesale-factor'), '1.111');
      expect(find.text('Example: retail 100.00 gives cost 75.00 and wholesale 85.00.'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('chemist-cost-factor')), 'abc');
      await tester.ensureVisible(find.byKey(const Key('chemist-save')));
      await tester.tap(find.byKey(const Key('chemist-save')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Enter the cost factor'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('chemist-cost-factor')), '0.8');
      await tester.enterText(find.byKey(const Key('chemist-wholesale-factor')), '1.2');
      await tester.pump();
      expect(find.text('Example: retail 100.00 gives cost 80.00 and wholesale 95.00.'), findsOneWidget);
      await tester.tap(find.byKey(const Key('chemist-auto-prices')));
      await tester.tap(find.byKey(const Key('chemist-save')));
      await tester.pumpAndSettle();
      final row = (await tester.runAsync(() => db.select(db.businessSettings).getSingle()))!;
      expect(row.autoPrices, isFalse);
      expect(row.costFactor, 8000);
      expect(row.wholesaleFactor, 12000);
      expect(row.chemistFeatures, isTrue, reason: 'the switch is kept');
    });
  });

  testWidgets('2.1.5: the dashboard expiry alert counts medicines, an expired one once', (tester) async {
    await setUpShop(tester, chemistOn: true);
    final amoxil = await seed(tester, 'Amoxil');
    final brufen = await seed(tester, 'Brufen');
    final panadol = await seed(tester, 'Panadol');
    await receive(tester, amoxil, 30, batch: 'OLD-1', expiry: '2026-11-30'); // expired
    await receive(tester, amoxil, 20, batch: 'NEW-2', expiry: '2027-01-15'); // soon, but Amoxil is counted as expired
    await receive(tester, brufen, 10, expiry: '2027-02-01'); // within 90 days
    await receive(tester, panadol, 10, expiry: '2028-01-01'); // far off
    // listened to, as the dashboard does (a provider nothing listens to is paused)
    final listening = container.listen(expiryAlertProvider, (_, _) {});
    addTearDown(listening.close);
    final alert = await tester.runAsync(() => container.read(expiryAlertProvider.future).timeout(const Duration(seconds: 20)));
    expect([alert!.expired, alert.expiringSoon, alert.total, alert.withinDays], [1, 1, 2, 90]);
  });

  group('Expiring soon', () {
    testWidgets('with the switch off it says so', (tester) async {
      await setUpShop(tester, chemistOn: false);
      await show(tester, const ExpiringSoonScreen());
      expect(find.textContaining('Chemist features are off'), findsOneWidget);
    });

    testWidgets('lists what has expired or expires soon; expired stock can be written off', (tester) async {
      await setUpShop(tester, chemistOn: true);
      final amoxil = await seed(tester, 'Amoxil');
      await receive(tester, amoxil, 30, batch: 'OLD-1', expiry: '2026-11-30'); // expired
      await receive(tester, amoxil, 20, batch: 'NEW-2', expiry: '2027-01-15'); // within 90 days
      await receive(tester, amoxil, 10, batch: 'FAR-3', expiry: '2028-01-01'); // not soon
      await show(tester, const ExpiringSoonScreen());

      expect(find.text('Amoxil'), findsNWidgets(2));
      expect(find.textContaining('expired 11-2026'), findsOneWidget);
      expect(find.textContaining('expires 01-2027'), findsOneWidget);
      expect(find.textContaining('01-2028'), findsNothing);
      expect(find.widgetWithText(OutlinedButton, 'Write off'), findsOneWidget, reason: 'only the expired batch');

      await tester.tap(find.widgetWithText(OutlinedButton, 'Write off'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-write-off')));
      await tester.pumpAndSettle();
      expect(find.text('30 of Amoxil written off.'), findsOneWidget);
      expect((await stored(tester, amoxil)).stockQty, 30);
      expect(find.textContaining('expired 11-2026'), findsNothing);
    });

    testWidgets('a cashier sees the same list but cannot write stock off (owner, 2026-12-11)', (tester) async {
      await setUpShop(tester, chemistOn: true);
      final amoxil = await seed(tester, 'Amoxil');
      await receive(tester, amoxil, 30, batch: 'OLD-1', expiry: '2026-11-30'); // expired
      await receive(tester, amoxil, 20, batch: 'NEW-2', expiry: '2027-01-15'); // within 90 days
      final cashier = User(
          id: owner.id, role: UserRole.cashier, name: 'Cashier', username: 'cashier', passwordHash: '', status: 'active');
      container = ProviderContainer(overrides: [
        sessionProvider.overrideWith(() => _Session(cashier)),
        appDatabaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(_Clock()),
      ]);
      addTearDown(container.dispose);
      await show(tester, const ExpiringSoonScreen());

      expect(find.textContaining('expired 11-2026'), findsOneWidget);
      expect(find.textContaining('expires 01-2027'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Write off'), findsNothing);
      expect((await stored(tester, amoxil)).stockQty, 50);
    });
  });

  group('product form', () {
    testWidgets('with the switch off there are no chemist fields', (tester) async {
      await setUpShop(tester, chemistOn: false);
      await open(tester, const ProductFormSheet());
      expect(find.byKey(const Key('product-prescription-only')), findsNothing);
      expect(find.byKey(const Key('pack-add')), findsNothing);
      expect(find.byKey(const Key('opening-expiry')), findsNothing);
    });

    testWidgets('a medicine is saved prescription-only with its packs, and they can be taken away again',
        (tester) async {
      await setUpShop(tester, chemistOn: true);
      final id = await seed(tester, 'Augmentin', packs: const [ProductPack(name: 'Box', units: 100, retailPrice: Money(40000))]);
      final product = await stored(tester, id);
      await open(tester, ProductFormSheet(existing: product));

      expect(find.byKey(const Key('pack-name-0')), findsOneWidget, reason: 'the pack it has');
      await tester.tap(find.byKey(const Key('product-prescription-only')));
      await tester.tap(find.byKey(const Key('pack-add')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('pack-name-1')), 'Strip');
      await tester.enterText(find.byKey(const Key('pack-units-1')), '10');
      await tester.enterText(find.byKey(const Key('pack-price-1')), '45');
      await tester.ensureVisible(find.text('Save changes'));
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();

      var saved = await stored(tester, id);
      expect(saved.prescriptionOnly, isTrue);
      expect(saved.packs, const [
        ProductPack(name: 'Box', units: 100, retailPrice: Money(40000)),
        ProductPack(name: 'Strip', units: 10, retailPrice: Money(4500)),
      ]);

      await open(tester, ProductFormSheet(key: UniqueKey(), existing: saved));
      await tester.tap(find.byKey(const Key('pack-remove-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pack-remove-0')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Save changes'));
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      saved = await stored(tester, id);
      expect(saved.packs, isEmpty);
      final column = (await tester.runAsync(
          () => db.customSelect("SELECT packs FROM products WHERE id = ?", variables: [Variable.withString(id)]).getSingle()))!;
      expect(column.read<String?>('packs'), '[]', reason: 'taken away, and that travels to every till');
    });

    testWidgets('2.1.5: the retail price fills in the cost (x 0.75) and the wholesale (cost x 1.111, nearest 5)',
        (tester) async {
      await setUpShop(tester, chemistOn: true);
      await open(tester, const ProductFormSheet());
      await tester.enterText(find.byKey(const Key('product-retail')), '100');
      await tester.pump();
      expect(fieldText(tester, 'product-cost'), '75.00');
      expect(fieldText(tester, 'product-wholesale'), '85.00');

      await tester.enterText(find.byKey(const Key('product-retail')), '33');
      await tester.pump();
      expect(fieldText(tester, 'product-cost'), '24.75', reason: 'the cost is not rounded');
      expect(fieldText(tester, 'product-wholesale'), '25.00', reason: '24.75 x 1.111 = 27.497, nearer 25 than 30');

      // a cost typed by hand gives the wholesale from it; the wholesale can still be typed
      await tester.enterText(find.byKey(const Key('product-cost')), '40');
      await tester.pump();
      expect(fieldText(tester, 'product-wholesale'), '45.00');
      await tester.enterText(find.byKey(const Key('product-wholesale')), '50');
      await tester.pump();
      expect(fieldText(tester, 'product-cost'), '40');
      expect(fieldText(tester, 'product-retail'), '33');

      // a cheap item (the owner's report, 2026-12-10): retail 2 gave a wholesale of 0.00
      await tester.enterText(find.byKey(const Key('product-retail')), '2');
      await tester.pump();
      expect(fieldText(tester, 'product-cost'), '1.50');
      expect(fieldText(tester, 'product-wholesale'), '1.67', reason: 'the nearest 5 (0) would be below the cost');
      await tester.enterText(find.byKey(const Key('product-cost')), '2');
      await tester.pump();
      expect(fieldText(tester, 'product-wholesale'), '2.00', reason: '2.22 would be above the retail price of 2');
    });

    testWidgets('2.1.5: no prices are filled in with the fill-in switched off, or without Chemist features',
        (tester) async {
      for (final chemistOn in [true, false]) {
        await setUpShop(tester, chemistOn: chemistOn);
        if (chemistOn) {
          await tester.runAsync(() =>
              BusinessSettingsRepositoryImpl(db, db.businessSettingsDao, SyncMetadataService(db), _Clock())
                  .updateChemistPricing(autoPrices: false, costFactor: 7500, wholesaleFactor: 11110));
        }
        await open(tester, ProductFormSheet(key: UniqueKey()));
        await tester.enterText(find.byKey(const Key('product-retail')), '100');
        await tester.pump();
        expect(fieldText(tester, 'product-cost'), '', reason: 'chemist $chemistOn');
        expect(fieldText(tester, 'product-wholesale'), '', reason: 'chemist $chemistOn');
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('2.1.5: a product being added is kept as a draft when the form is left, until it is created',
        (tester) async {
      await setUpShop(tester, chemistOn: true);
      Future<String?> draft() async => (await tester.runAsync(() => db
              .customSelect("SELECT value FROM local_safety_state WHERE id = '$productFormDraftKey'")
              .getSingleOrNull()))
          ?.read<String>('value');
      void goBack() => tester.state<NavigatorState>(find.byType(Navigator)).pop();

      await open(tester, const ProductFormSheet());
      await tester.enterText(find.byKey(const Key('product-name')), 'Amoxil 500');
      await tester.enterText(find.byKey(const Key('product-retail')), '120');
      await tester.tap(find.byKey(const Key('pack-add')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('pack-name-0')), 'Strip');
      await tester.pumpAndSettle();
      goBack();
      await tester.pumpAndSettle();
      expect(await draft(), contains('Amoxil 500'));

      // opened again: it is all there
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('What you typed last time was kept.'), findsOneWidget);
      expect(fieldText(tester, 'product-name'), 'Amoxil 500');
      expect(fieldText(tester, 'product-retail'), '120');
      expect(fieldText(tester, 'product-cost'), '90.00');
      expect(fieldText(tester, 'pack-name-0'), 'Strip');

      // Start over: an empty form, and no draft
      await tester.tap(find.byKey(const Key('product-draft-discard')));
      await tester.pumpAndSettle();
      expect(fieldText(tester, 'product-name'), '');
      expect(find.byKey(const Key('pack-name-0')), findsNothing);
      expect(await draft(), isNull);

      // a product that is created leaves no draft behind
      await tester.enterText(find.byKey(const Key('product-name')), 'Brufen');
      await tester.enterText(find.byKey(const Key('product-retail')), '20');
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Medicines').last);
      await tester.pumpAndSettle();
      expect(await draft(), contains(categoryId), reason: 'the category is kept too');
      await tester.ensureVisible(find.text('Create product'));
      await tester.tap(find.text('Create product'));
      await tester.pumpAndSettle();
      expect(find.text('open'), findsOneWidget, reason: 'the form closed');
      expect(await draft(), isNull);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('What you typed last time was kept.'), findsNothing);
      expect(fieldText(tester, 'product-name'), '');
    });

    testWidgets('a pack the form cannot save says why', (tester) async {
      await setUpShop(tester, chemistOn: true);
      final id = await seed(tester, 'Panadol');
      await open(tester, ProductFormSheet(existing: await stored(tester, id)));
      await tester.tap(find.byKey(const Key('pack-add')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('pack-name-0')), 'Strip');
      await tester.enterText(find.byKey(const Key('pack-units-0')), '1');
      await tester.enterText(find.byKey(const Key('pack-price-0')), '45');
      await tester.ensureVisible(find.text('Save changes'));
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      expect(find.textContaining('between 2 and'), findsOneWidget);
      expect((await stored(tester, id)).packs, isEmpty);
    });
  });

  testWidgets('Adjust stock records the batch and expiry of stock coming in', (tester) async {
    await setUpShop(tester, chemistOn: true);
    final id = await seed(tester, 'Brufen');
    await open(tester, StockAdjustmentSheet(product: await stored(tester, id)));
    await tester.enterText(find.byType(TextField).first, '24');
    await tester.enterText(find.byKey(const Key('adjust-batch')), 'BX-9');
    await tester.enterText(find.descendant(of: find.byKey(const Key('adjust-expiry')), matching: find.byType(TextField)),
        '06-2027');
    expect(find.byKey(const Key('purchase-date')), findsOneWidget);
    await tester.tap(find.text('Record purchase'));
    await tester.pumpAndSettle();
    expect((await stored(tester, id)).stockQty, 24);
    final movement = (await tester.runAsync(
        () => (db.select(db.stockMovements)..where((m) => m.productId.equals(id))).getSingle()))!;
    expect(movement.batchNumber, 'BX-9');
    expect(movement.expiryDate, '2027-06-30');
    expect(movement.movementType, 'purchase');
    expect(movement.note, startsWith('Purchase date: '));
  });
  testWidgets('Adjust stock with no quantity changes only the expiry of what is in stock (owner, 2026-12-10)',
      (tester) async {
    await setUpShop(tester, chemistOn: true);
    final id = await seed(tester, 'PCM');
    await receive(tester, id, 1, expiry: '2027-12-31');
    await open(tester, StockAdjustmentSheet(product: await stored(tester, id)));
    expect(find.textContaining('Leave empty to only change the expiry of the 1 in stock'), findsOneWidget);
    await tester.enterText(find.descendant(of: find.byKey(const Key('adjust-expiry')), matching: find.byType(TextField)),
        '12-2026');
    await tester.tap(find.text('Apply adjustment'));
    await tester.pumpAndSettle();
    expect(find.byType(StockAdjustmentSheet), findsNothing, reason: 'saved and closed');
    expect((await stored(tester, id)).stockQty, 1);
    final movements = (await tester.runAsync(
        () => (db.select(db.stockMovements)..where((m) => m.productId.equals(id))).get()))!;
    expect([for (final m in movements) '${m.quantity} ${m.expiryDate}']..sort(),
        ['-1 2026-12-31', '1 2026-12-31', '1 2027-12-31']);
  });

  testWidgets('the expiry picker is months of a year, opening on this year', (tester) async {
    await setUpShop(tester, chemistOn: true);
    final id = await seed(tester, 'PCM');
    await open(tester, StockAdjustmentSheet(product: await stored(tester, id)));
    await tester.tap(find.byKey(const Key('expiry-pick')));
    await tester.pumpAndSettle();
    final year = DateTime.now().year;
    expect(tester.widget<Text>(find.byKey(const Key('expiry-year'))).data, '$year');
    await tester.tap(find.byKey(const Key('expiry-month-12')));
    await tester.pumpAndSettle();
    final field = find.descendant(of: find.byKey(const Key('adjust-expiry')), matching: find.byType(TextField));
    expect(tester.widget<TextField>(field).controller!.text, '12-$year');
    // opened again, it starts on the chosen month's year; the arrows move the year
    await tester.tap(find.byKey(const Key('expiry-pick')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('expiry-year-next')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('expiry-month-3')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, '03-${year + 1}');
  });
  group('typing an expiry (owner, 2026-12-10: the dash comes by itself)', () {
    TextEditingValue typed(String before, String after) => const ExpiryMonthYearFormatter().formatEditUpdate(
        TextEditingValue(text: before), TextEditingValue(text: after, selection: TextSelection.collapsed(offset: after.length)));
    test('after the month', () {
      expect(typed('1', '12').text, '12-');
      expect(typed('', '3').text, '03-');
      expect(typed('', '1').text, '1', reason: 'could still be 10, 11 or 12');
      expect(typed('1', '1/').text, '01-');
      expect(typed('12-', '12--').text, '12-', reason: 'a dash typed anyway is not doubled');
      expect(typed('12-', '12-/').text, '12-');
      expect(typed('12-202', '12-2027').text, '12-2027');
      expect(typed('12-2027', '12-20271').text, '12-2027', reason: 'at most MM-YYYY');
      expect(typed('', '122027').text, '12-2027', reason: 'pasted');
      expect(typed('12-', '12').text, '12', reason: 'backspace over the dash works');
      expect(expiryDateForStorage('${typed('1', '12').text}2027'), '2027-12-31');
    });
  });
  testWidgets('50 medicines expiring (owner, 2026-12-10): all listed, scrolls, writing one off keeps the place',
      (tester) async {
    await setUpShop(tester, chemistOn: true);
    tester.view.physicalSize = const Size(400, 800); // a phone
    final names = <String>[];
    await tester.runAsync(() async {
      for (var i = 1; i <= 50; i++) {
        final name = i == 7
            ? 'Amoxicillin and Clavulanate Potassium Tablets 625mg (Augmentin) - pack of 14'
            : 'Medicine ${i.toString().padLeft(2, '0')}';
        names.add(name);
        final id = await products.create(Product(
          id: '',
          sku: 'SKU-$i',
          name: name,
          categoryId: categoryId,
          retailPrice: const Money(500),
          wholesalePrice: const Money(500),
          costPrice: const Money(300),
          stockQty: 0,
          reorderLevel: 2,
          status: 'active',
        ));
        // 1-20 expired (October, November), 21-50 expire within 90 days (December to February)
        final expiry = i <= 10 ? '2026-10-31' : i <= 20 ? '2026-11-30' : i <= 35 ? '2026-12-31' : '2027-02-28';
        await stock.applyMovement(
            productId: id, movementType: 'purchase', delta: 5, batchNumber: 'B$i', expiryDate: expiry);
      }
    });
    await show(tester, const ExpiringSoonScreen());
    expect(tester.takeException(), isNull, reason: 'nothing overflows, the long name included');

    final list = find.byType(Scrollable).first;
    // every one of the 50 can be scrolled to
    for (final name in [names[0], names[6], names[19], names[34], names[49]]) {
      await tester.scrollUntilVisible(find.text(name), 300, scrollable: list);
      expect(find.text(name), findsOneWidget, reason: name);
    }
    expect(tester.takeException(), isNull);

    // write off the 20th (the last expired one), far down the list: the list stays where it was
    await tester.scrollUntilVisible(find.text(names[19]), -300, scrollable: list);
    await tester.pumpAndSettle();
    final before = tester.state<ScrollableState>(list).position.pixels;
    expect(before, greaterThan(500), reason: 'scrolled well down');
    final tile = find.ancestor(of: find.text(names[19]), matching: find.byType(Card));
    await tester.ensureVisible(find.descendant(of: tile, matching: find.text('Write off')));
    await tester.pumpAndSettle();
    final at = tester.state<ScrollableState>(list).position.pixels;
    await tester.tap(find.descendant(of: tile, matching: find.text('Write off')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-write-off')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(find.text('5 of ${names[19]} written off.'), findsOneWidget);
    expect(find.text(names[19]), findsNothing, reason: 'gone from the list');
    expect(tester.state<ScrollableState>(list).position.pixels, closeTo(at, 200),
        reason: 'not thrown back to the top of a 50-medicine list');
    expect(tester.takeException(), isNull);
  });
}
