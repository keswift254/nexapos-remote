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
import 'package:nexapos_mobile/features/products/product_form_sheet.dart';

import 'package:nexapos_mobile/domain/services/category_service.dart';
import 'package:nexapos_mobile/features/checkout/cart_notifier.dart';
import 'package:nexapos_mobile/features/checkout/cart_screen.dart';
import 'package:nexapos_mobile/features/products/products_screen.dart';
import 'package:nexapos_mobile/features/products/stock_level.dart';

/// 2.1.14 (owner, 2026-12-19) on a real (in-memory) database: a medicine's next expiry date and batch number beside its
/// price in Inventory and in the New Sale cart, its current batches when it is edited, its category in both, its stock
/// green above the reorder level and red at or below it (also while it is in the cart), a category made right from the
/// product form, and the usual medicine categories added once.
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

  /// The plain text of the rich Text with [key].
  String richText(WidgetTester tester, Key key) => tester.widget<Text>(find.byKey(key)).textSpan!.toPlainText();

  Future<List<Category>> categories(WidgetTester tester) async =>
      (await tester.runAsync(() => CategoryRepositoryImpl(db, db.categoriesDao, SyncMetadataService(db), _Clock(), UuidIdGenerator()).getAll()))!;

  /// Amoxil: 10 of batch B1 (03-2027) and 5 of B2 (08-2027) on the shelf.
  Future<String> amoxil(WidgetTester tester) async {
    final id = await seed(tester, 'Amoxil');
    await receive(tester, id, 10, batch: 'B1', expiry: '2027-03-31');
    await receive(tester, id, 5, batch: 'B2', expiry: '2027-08-31');
    return id;
  }

  group('Inventory', () {
    testWidgets('shows the category, the price, then the batch that sells next with its expiry', (tester) async {
      await setUpShop(tester, chemistOn: true);
      final id = await amoxil(tester);
      final expired = await seed(tester, 'Old syrup');
      await receive(tester, expired, 4, expiry: '2026-11-30');
      await show(tester, const ProductsScreen());

      expect(richText(tester, Key('inventory-subtitle-$id')), 'Medicines · KES 5.00 · Exp 03-2027 · Batch B1 · +1 more batch');
      expect(richText(tester, Key('inventory-subtitle-$expired')), 'Medicines · KES 5.00 · Expired 11-2026');
    });

    testWidgets('without Chemist features there is no expiry', (tester) async {
      await setUpShop(tester, chemistOn: false);
      final id = await amoxil(tester);
      await show(tester, const ProductsScreen());
      expect(richText(tester, Key('inventory-subtitle-$id')), 'Medicines · KES 5.00');
    });

    testWidgets('stock is green above the reorder level and red at or below it', (tester) async {
      await setUpShop(tester, chemistOn: false);
      final high = await amoxil(tester); // 15, reorder level 2
      final low = await seed(tester, 'Panadol');
      await receive(tester, low, 2); // at the reorder level
      await show(tester, const ProductsScreen());
      final scheme = Theme.of(tester.element(find.text('15 in stock'))).colorScheme;
      expect(tester.widget<Text>(find.text('15 in stock')).style!.color, isNot(scheme.error));
      final green = stockLevelColor(tester.element(find.text('15 in stock')), await stored(tester, high));
      expect(tester.widget<Text>(find.text('15 in stock')).style!.color, green);
      expect(green, const Color(0xFF1B6B2F));
      expect(tester.widget<Text>(find.text('2 in stock')).style!.color, scheme.error);
    });
  });

  group('New Sale', () {
    testWidgets('the list and the cart line show category, expiry and the stock - also once it is in the cart',
        (tester) async {
      await setUpShop(tester, chemistOn: true);
      final id = await amoxil(tester);
      await show(tester, const CartScreen());

      await tester.enterText(find.byKey(const Key('cart-search')), 'amox');
      await tester.pump();
      expect(richText(tester, Key('cart-search-details-$id')), 'KES 5.00 · Medicines · Exp 03-2027 · Batch B1 · +1 more batch');

      container.read(cartProvider.notifier).addProduct(await stored(tester, id));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('cart-search-in-cart-$id')), findsOneWidget);
      expect(
          find.descendant(of: find.byKey(Key('cart-search-in-inventory-$id')), matching: find.text('15 in stock')),
          findsOneWidget,
          reason: 'its stock stays in sight while it is in the cart');
      expect(richText(tester, Key('cart-line-details-$id|')),
          'KES 5.00 each · Medicines · Exp 03-2027 · Batch B1 · +1 more batch · 15 in stock');
    });
  });

  group('Edit product', () {
    testWidgets('shows the expiry dates and batches on the shelf', (tester) async {
      await setUpShop(tester, chemistOn: true);
      final id = await amoxil(tester);
      await open(tester, ProductFormSheet(existing: await stored(tester, id)));
      expect(find.text('Expiry dates on the shelf'), findsOneWidget);
      expect(find.text('Exp 03-2027 · Batch B1 · 10 left'), findsOneWidget);
      expect(find.text('Exp 08-2027 · Batch B2 · 5 left'), findsOneWidget);
    });

    testWidgets('a product with no expiry date entered says so', (tester) async {
      await setUpShop(tester, chemistOn: true);
      final id = await seed(tester, 'Plaster');
      await receive(tester, id, 3);
      await open(tester, ProductFormSheet(existing: await stored(tester, id)));
      expect(find.textContaining('No expiry date entered'), findsOneWidget);
    });

    testWidgets('without Chemist features no batches show', (tester) async {
      await setUpShop(tester, chemistOn: false);
      final id = await amoxil(tester);
      await open(tester, ProductFormSheet(existing: await stored(tester, id)));
      expect(find.text('Edit product'), findsOneWidget);
      expect(find.byKey(const Key('product-shelf-batches')), findsNothing);
    });
  });

  group('A new category from the product form', () {
    Future<void> addCategory(WidgetTester tester, String name) async {
      await tester.tap(find.byKey(const Key('product-category-new')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('new-category-name')), name);
      await tester.tap(find.byKey(const Key('new-category-save')));
      await tester.pumpAndSettle();
    }

    String picked(WidgetTester tester) => tester
        .widget<DropdownButton<String>>(find.descendant(
            of: find.byWidgetPredicate((w) => w.key is ValueKey && '${(w.key as ValueKey).value}'.startsWith('product-category-')),
            matching: find.byType(DropdownButton<String>)))
        .value!;

    testWidgets('is made and picked; a name the shop has is picked, not made twice', (tester) async {
      await setUpShop(tester, chemistOn: false);
      await open(tester, const ProductFormSheet());

      await addCategory(tester, 'Antibiotics');
      final made = (await categories(tester)).singleWhere((c) => c.name == 'Antibiotics');
      expect(picked(tester), made.id);

      await addCategory(tester, '  medicines ');
      expect(picked(tester), categoryId, reason: 'the shop has "Medicines" already');
      expect((await categories(tester)).length, 2);
      expect(find.text('"Medicines" is already a category - it is picked.'), findsOneWidget);
    });
  });

  group('The usual medicine categories', () {
    testWidgets('are added once each, whatever the capitals, and a disabled one is left as it is', (tester) async {
      await setUpShop(tester, chemistOn: false);
      final service = container.read(categoryServiceProvider);
      await tester.runAsync(() async {
        await service.create('PAINKILLERS');
        final baby = (await service.create('Baby care')).when(ok: (c) => c, failure: (m) => throw StateError(m));
        await service.setActive(baby.id, false);
      });
      final added = (await tester.runAsync(() => service.addMissing(commonMedicineCategories)))!;
      expect(added, commonMedicineCategories.length - 2);
      final all = await categories(tester);
      expect(all.where((c) => c.name.toLowerCase() == 'painkillers').length, 1);
      expect(all.singleWhere((c) => c.name == 'Baby care').isActive, isFalse);
      expect((await tester.runAsync(() => service.addMissing(commonMedicineCategories)))!, 0);
    });
  });
}
