import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/local/database.dart' hide Product, User;
import 'package:nexapos_mobile/data/repositories/product_repository_impl.dart';
import 'package:nexapos_mobile/domain/entities/product.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/repositories/product_repository.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/features/checkout/cart_notifier.dart';
import 'package:nexapos_mobile/features/checkout/cart_screen.dart';
import 'package:nexapos_mobile/features/products/products_screen.dart';

/// 1.0.101: one cart can have lines at the retail price and lines at the wholesale price. Each line with a wholesale
/// price has its own Retail/Wholesale switch; the cart's Retail/Wholesale choice puts every line at that price and is
/// what new lines get.
class _Session extends SessionNotifier {
  @override
  User? build() => const User(
        id: 'cashier-1',
        role: UserRole.cashier,
        name: 'Cashier',
        username: 'cashier',
        passwordHash: 'irrelevant-for-this-test',
        status: 'active',
      );
}

class _NoopProductRepository implements ProductRepository {
  const _NoopProductRepository();
  @override
  Future<Product?> findByBarcode(String barcode) async => null;
  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName} was not expected');
}

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  ProviderContainer buildContainer() {
    final container = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWithValue(db),
      sessionProvider.overrideWith(_Session.new),
      allProductsProvider.overrideWith((ref) async => []),
      productRepositoryProvider.overrideWithValue(const _NoopProductRepository()),
    ]);
    addTearDown(container.dispose);
    return container;
  }

  Product product(String id, {required int retail, required int wholesale}) => Product(
        id: id,
        sku: 'SKU-$id',
        name: 'Product $id',
        categoryId: 'cat',
        retailPrice: Money(retail),
        wholesalePrice: Money(wholesale),
        costPrice: const Money(50),
        stockQty: 100,
        reorderLevel: 0,
        status: 'active',
      );

  final sugar = product('sugar', retail: 15000, wholesale: 12000);
  final rice = product('rice', retail: 20000, wholesale: 17000);
  final salt = product('salt', retail: 5000, wholesale: 4500);

  group('the cart', () {
    test('one line switched to wholesale: only that line changes price, and the cart says it mixes them', () {
      final container = buildContainer();
      final cart = container.read(cartProvider.notifier);
      cart.addProduct(sugar);
      cart.addProduct(rice);

      cart.setLineWholesale(0, true);

      var state = container.read(cartProvider);
      expect(state.saleType, 'retail', reason: 'the cart choice stays what new lines get');
      expect(state.items[0].unitPrice, const Money(12000));
      expect(state.items[1].unitPrice, const Money(20000));
      expect(state.isMixed, isTrue);
      expect(state.subtotal, const Money(32000));

      cart.addProduct(salt);
      cart.addProduct(sugar);
      state = container.read(cartProvider);
      expect(state.items[2].unitPrice, const Money(5000), reason: 'a new line is at the cart choice');
      expect(state.items[0].quantity, 2);
      expect(state.items[0].unitPrice, const Money(12000), reason: 'more of a line keeps that line price');

      cart.setLineWholesale(0, false);
      state = container.read(cartProvider);
      expect(state.items[0].unitPrice, const Money(15000));
      expect(state.isMixed, isFalse);
    });

    test('the cart Retail or Wholesale choice puts every line at that price', () {
      final container = buildContainer();
      final cart = container.read(cartProvider.notifier);
      cart.addProduct(sugar);
      cart.addProduct(rice);
      cart.setLineWholesale(1, true);
      expect(container.read(cartProvider).isMixed, isTrue);

      cart.setSaleType('wholesale');
      var state = container.read(cartProvider);
      expect(state.items.map((i) => i.unitPrice), [const Money(12000), const Money(17000)]);
      expect(state.isMixed, isFalse);

      cart.setSaleType('retail');
      state = container.read(cartProvider);
      expect(state.items.map((i) => i.unitPrice), [const Money(15000), const Money(20000)]);
      expect(state.isMixed, isFalse);
    });

    test('a manual item is never switched and never makes a cart mixed', () {
      final container = buildContainer();
      final cart = container.read(cartProvider.notifier);
      cart.addManualItem(name: 'Delivery', quantity: 1, price: const Money(30000));
      cart.addProduct(sugar);
      cart.setLineWholesale(0, true);
      cart.setLineWholesale(1, true);
      final state = container.read(cartProvider);
      expect(state.items[0].unitPrice, const Money(30000));
      expect(state.items[1].unitPrice, const Money(12000));
      expect(state.isMixed, isFalse);
    });

    test('each line keeps its own price through an app restart', () async {
      final first = buildContainer();
      first.read(cartProvider.notifier)
        ..addProduct(sugar)
        ..addProduct(rice)
        ..setLineWholesale(1, true);
      await pumpEventQueue();

      final second = buildContainer();
      await second.read(cartProvider.notifier).restore();
      final state = second.read(cartProvider);
      expect(state.items.map((i) => i.unitPrice), [const Money(15000), const Money(17000)]);
      expect(state.items.map((i) => i.wholesaleIn(state.saleType)), [false, true]);
      expect(state.isMixed, isTrue);
    });

    test('a cart saved by 1.0.100 (no price type on its lines) has every line at its sale type, as it was', () async {
      final oldDraft = {
        'items': [
          {
            'productId': 'sugar',
            'name': 'Sugar',
            'unitPriceCents': 12000,
            'costPriceCents': 50,
            'quantity': 1,
            'retailPriceCents': 15000,
            'wholesalePriceCents': 12000,
          },
        ],
        'saleType': 'wholesale',
        'discount': 0,
        'customerName': '',
        'customerPhone': '',
        'paymentMethod': 'cash',
        'referenceNote': '',
        'cashReceived': 0,
      };
      await db.customStatement(
        "INSERT OR REPLACE INTO local_safety_state(id,value) VALUES('cart_draft',?)",
        [jsonEncode(oldDraft)],
      );
      final container = buildContainer();
      await container.read(cartProvider.notifier).restore();
      final state = container.read(cartProvider);
      expect(state.items.single.wholesale, isNull);
      expect(state.items.single.wholesaleIn(state.saleType), isTrue);
      expect(state.items.single.unitPrice, const Money(12000));
      expect(state.isMixed, isFalse);
    });
  });

  testWidgets('the cart screen: a line switched on its own, and a product without a wholesale price has no switch',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = buildContainer();
    final cart = container.read(cartProvider.notifier);
    cart.addProduct(sugar);
    cart.addProduct(product('bread', retail: 6000, wholesale: 0));
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MaterialApp(home: CartScreen())));
    await tester.pumpAndSettle();

    final sugarSwitch = find.byKey(const Key('cart-line-type-sugar|'));
    expect(sugarSwitch, findsOneWidget);
    expect(find.byKey(const Key('cart-line-type-bread|')), findsNothing, reason: 'switching would change nothing');
    expect(find.descendant(of: sugarSwitch, matching: find.text('Retail')), findsOneWidget);
    expect(find.byKey(const Key('cart-mixed-note')), findsNothing);

    await tester.tap(sugarSwitch);
    await tester.pumpAndSettle();

    expect(find.text('KES 120.00 each'), findsOneWidget);
    expect(find.text('KES 60.00 each'), findsOneWidget);
    expect(find.descendant(of: sugarSwitch, matching: find.text('Wholesale')), findsOneWidget);
    expect(container.read(cartProvider).saleType, 'retail');
    expect(container.read(cartProvider).subtotal, const Money(18000));

    // Sugar at wholesale, bread at retail: the sale now has both.
    expect(find.byKey(const Key('cart-mixed-note')), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Retail'));
    await tester.pumpAndSettle();
    expect(find.text('KES 150.00 each'), findsOneWidget);
    expect(find.byKey(const Key('cart-mixed-note')), findsNothing);
  });
}
