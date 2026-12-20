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

import 'package:nexapos_mobile/features/checkout/cart_notifier.dart';
import 'package:nexapos_mobile/features/checkout/cart_screen.dart';
import 'package:nexapos_mobile/features/products/products_screen.dart';
import 'package:nexapos_mobile/domain/services/app_security_service.dart';
import 'package:nexapos_mobile/features/auth/login_screen.dart';
import 'package:nexapos_mobile/features/products/expiring_soon_screen.dart';
import 'package:nexapos_mobile/features/products/shelf_expiry.dart';

/// 2.1.16 (owner, 2026-12-21), on a real (in-memory) database: a medicine that expires within the warning days shows
/// "Expires soon" in amber on a cart line and in Inventory; the Expiring Soon list has a search and tapping a medicine
/// opens it; the sign-in screen shows the NexaPOS logo.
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

class _NoQuickSignIn extends AppSecurityService {
  _NoQuickSignIn(super.ref);
  @override
  Future<bool> canUseBiometricLogin() async => false;
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late ProductRepositoryImpl products;
  late StockService stock;
  late String categoryId;
  late User owner;

  Future<void> setUpShop(WidgetTester tester, {required bool chemistOn, UserRole role = UserRole.admin}) async {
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
        role: role,
      ))
          .when(ok: (u) => u, failure: (m) => throw StateError(m));
    });
    container = ProviderContainer(overrides: [
      appSecurityServiceProvider.overrideWith(_NoQuickSignIn.new),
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


  /// Amoxil: 10 of batch B1 (03-2027) and 5 of B2 (08-2027) on the shelf - beyond the warning days.
  Future<String> amoxil(WidgetTester tester) async {
    final id = await seed(tester, 'Amoxil');
    await receive(tester, id, 10, batch: 'B1', expiry: '2027-03-31');
    await receive(tester, id, 5, batch: 'B2', expiry: '2027-08-31');
    return id;
  }

  /// Panadol: 6 of batch P7 expiring 01-2027 - within the 90 warning days of 5 Dec 2026.
  Future<String> panadol(WidgetTester tester) async {
    final id = await seed(tester, 'Panadol');
    await receive(tester, id, 6, batch: 'P7', expiry: '2027-01-31');
    return id;
  }

  group('Expires soon (amber)', () {
    test('within the warning days, not expired, the day itself counts', () {
      const today = '2026-12-05', limit = '2027-03-05';
      const soon = ShelfExpiry(expiryDate: '2027-01-31', batchNumber: null, otherBatches: 0);
      const lastDay = ShelfExpiry(expiryDate: '2027-03-05', batchNumber: null, otherBatches: 0);
      const later = ShelfExpiry(expiryDate: '2027-03-06', batchNumber: null, otherBatches: 0);
      const expired = ShelfExpiry(expiryDate: '2026-12-04', batchNumber: null, otherBatches: 0);
      expect(soon.isExpiringSoon(today, limit), isTrue);
      expect(lastDay.isExpiringSoon(today, limit), isTrue);
      expect(later.isExpiringSoon(today, limit), isFalse);
      expect(expired.isExpiringSoon(today, limit), isFalse, reason: 'expired is red, not amber');
      expect(soon.isExpiringSoon(today, null), isFalse, reason: 'no window known yet: plain');
      expect(soon.label(today: today, soonLimit: limit), 'Expires soon 01-2027');
      expect(soon.label(today: today), 'Exp 01-2027');
      expect(expired.label(today: today, soonLimit: limit), 'Expired 12-2026');
    });

    testWidgets('a cart line shows "Expires soon" in amber; later stock stays plain, expired stays red', (tester) async {
      await setUpShop(tester, chemistOn: true);
      final soonId = await panadol(tester);
      final laterId = await amoxil(tester);
      final oldId = await seed(tester, 'Old syrup');
      await receive(tester, oldId, 4, expiry: '2026-11-30');
      await show(tester, const CartScreen());
      for (final id in [soonId, laterId, oldId]) {
        container.read(cartProvider.notifier).addProduct(await stored(tester, id));
      }
      await tester.pumpAndSettle();

      expect(richText(tester, Key('cart-line-details-$soonId|')),
          'KES 5.00 each · Medicines · Expires soon 01-2027 · Batch P7 · 6 in stock');
      expect(richText(tester, Key('cart-line-details-$laterId|')),
          'KES 5.00 each · Medicines · Exp 03-2027 · Batch B1 · +1 more batch · 15 in stock');
      expect(richText(tester, Key('cart-line-details-$oldId|')), 'KES 5.00 each · Medicines · Expired 11-2026 · 4 in stock');

      final context = tester.element(find.byKey(Key('cart-line-details-$soonId|')));
      Color? colourOf(String id, String text) {
        Color? found;
        tester.widget<Text>(find.byKey(Key('cart-line-details-$id|'))).textSpan!.visitChildren((span) {
          if (span is TextSpan && span.text == text) found = span.style?.color;
          return true;
        });
        return found;
      }

      expect(colourOf(soonId, 'Expires soon 01-2027 · Batch P7'), expiresSoonColor(context));
      expect(colourOf(oldId, 'Expired 11-2026'), Theme.of(context).colorScheme.error);
      expect(colourOf(laterId, 'Exp 03-2027 · Batch B1 · +1 more batch'), isNull);
    });

    testWidgets('the window follows the warning days in Chemist settings', (tester) async {
      await setUpShop(tester, chemistOn: true);
      await tester.runAsync(() => BusinessSettingsRepositoryImpl(db, db.businessSettingsDao, SyncMetadataService(db), _Clock())
          .updateChemistFeatures(enabled: true, expiryWarningDays: 30));
      final soonId = await panadol(tester); // 01-2027 is beyond 30 days now
      await show(tester, const ProductsScreen());
      expect(richText(tester, Key('inventory-subtitle-$soonId')), 'Medicines · KES 5.00 · Exp 01-2027 · Batch P7');
    });

    testWidgets('Inventory shows it too', (tester) async {
      await setUpShop(tester, chemistOn: true);
      final soonId = await panadol(tester);
      await show(tester, const ProductsScreen());
      expect(richText(tester, Key('inventory-subtitle-$soonId')), 'Medicines · KES 5.00 · Expires soon 01-2027 · Batch P7');
    });
  });

  group('Expiring Soon screen', () {
    Future<void> showList(WidgetTester tester) async {
      await panadol(tester);
      final oldId = await seed(tester, 'Old syrup');
      await receive(tester, oldId, 4, batch: 'S2', expiry: '2026-11-30');
      await show(tester, const ExpiringSoonScreen());
    }

    testWidgets('search by medicine name or batch number, any capitals', (tester) async {
      await setUpShop(tester, chemistOn: true);
      await showList(tester);
      expect(find.text('Panadol'), findsOneWidget);
      expect(find.text('Old syrup'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('expiring-search')), 'PANA');
      await tester.pump();
      expect(find.text('Panadol'), findsOneWidget);
      expect(find.text('Old syrup'), findsNothing);

      await tester.enterText(find.byKey(const Key('expiring-search')), 's2');
      await tester.pump();
      expect(find.text('Panadol'), findsNothing);
      expect(find.text('Old syrup'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('expiring-search')), 'insulin');
      await tester.pump();
      expect(find.text('No medicine matches "insulin".'), findsOneWidget);

      await tester.tap(find.byTooltip('Clear the search'));
      await tester.pump();
      expect(find.text('Panadol'), findsOneWidget);
      expect(find.text('Old syrup'), findsOneWidget);
    });

    testWidgets('an administrator taps a medicine: its product form opens', (tester) async {
      await setUpShop(tester, chemistOn: true);
      await showList(tester);
      await tester.tap(find.text('Panadol'));
      await tester.pumpAndSettle();
      expect(find.text('Edit product'), findsOneWidget);
      expect(find.text('Exp 01-2027 · Batch P7 · 6 left'), findsOneWidget);
    });

    testWidgets('a cashier taps a medicine: its price, stock and batches, no form', (tester) async {
      await setUpShop(tester, chemistOn: true, role: UserRole.cashier);
      await showList(tester);
      await tester.tap(find.text('Panadol'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('expiring-product-details')), findsOneWidget);
      expect(find.text('Price KES 5.00 · 6 in stock'), findsOneWidget);
      expect(find.text('Exp 01-2027 · Batch P7 · 6 left'), findsOneWidget);
      expect(find.text('Edit product'), findsNothing);
      expect(find.text('Write off'), findsNothing);
    });
  });

  testWidgets('the sign-in screen shows the NexaPOS logo', (tester) async {
    await setUpShop(tester, chemistOn: false);
    await show(tester, const LoginScreen());
    final logo = tester.widget<Image>(find.byKey(const ValueKey('loginLogo')));
    expect((logo.image as AssetImage).assetName, 'assets/branding/nexapos_logo.png');
    expect(find.byIcon(Icons.point_of_sale), findsNothing, reason: 'the asset loads, so no fallback icon');
    expect(find.text('Username'), findsOneWidget);
  });
}
