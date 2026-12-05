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
import 'package:nexapos_mobile/domain/entities/product.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/services/auth_service.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/domain/services/stock_service.dart';
import 'package:nexapos_mobile/features/products/expiring_soon_screen.dart';
import 'package:nexapos_mobile/features/products/product_form_sheet.dart';
import 'package:nexapos_mobile/features/products/stock_adjustment_sheet.dart';
import 'package:nexapos_mobile/features/settings/chemist_settings_screen.dart';

/// Chemist features (1.0.100) screens on a real (in-memory) database: the switch in Settings, the Expiring soon list
/// with its write-off, and the product form and Adjust stock with their chemist fields - shown only while the switch is on.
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

  Future<Product> stored(WidgetTester tester, String id) async => (await tester.runAsync(() => products.findById(id)))!;

  group('Settings > Chemist features', () {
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
      expect(find.text('Chemist features are on for this shop.'), findsOneWidget);
      final row = (await tester.runAsync(() => db.select(db.businessSettings).getSingle()))!;
      expect(row.chemistFeatures, isTrue);
      expect(row.expiryWarningDays, 60);
    });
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
      expect(find.textContaining('expired 30 Nov 2026'), findsOneWidget);
      expect(find.textContaining('expires 15 Jan 2027'), findsOneWidget);
      expect(find.textContaining('1 Jan 2028'), findsNothing);
      expect(find.widgetWithText(OutlinedButton, 'Write off'), findsOneWidget, reason: 'only the expired batch');

      await tester.tap(find.widgetWithText(OutlinedButton, 'Write off'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-write-off')));
      await tester.pumpAndSettle();
      expect(find.text('30 of Amoxil written off.'), findsOneWidget);
      expect((await stored(tester, amoxil)).stockQty, 30);
      expect(find.textContaining('expired 30 Nov 2026'), findsNothing);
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
        '2027-06-30');
    await tester.tap(find.text('Apply adjustment'));
    await tester.pumpAndSettle();
    expect((await stored(tester, id)).stockQty, 24);
    final movement = (await tester.runAsync(
        () => (db.select(db.stockMovements)..where((m) => m.productId.equals(id))).getSingle()))!;
    expect(movement.batchNumber, 'BX-9');
    expect(movement.expiryDate, '2027-06-30');
  });
}
