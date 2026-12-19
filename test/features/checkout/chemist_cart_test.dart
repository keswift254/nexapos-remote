import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/core/result.dart';
import 'package:nexapos_mobile/core/utils/clock.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/local/database.dart' hide Product, Sale, User;
import 'package:nexapos_mobile/data/local/sync_metadata.dart';
import 'package:nexapos_mobile/data/repositories/business_settings_repository_impl.dart';
import 'package:nexapos_mobile/data/repositories/product_repository_impl.dart';
import 'package:nexapos_mobile/domain/entities/cart_item.dart';
import 'package:nexapos_mobile/domain/entities/prescription.dart';
import 'package:nexapos_mobile/domain/entities/product.dart';
import 'package:nexapos_mobile/domain/entities/sale.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/repositories/product_repository.dart';
import 'package:nexapos_mobile/domain/services/checkout_service.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/features/checkout/cart_notifier.dart';
import 'package:nexapos_mobile/features/checkout/cart_screen.dart';
import 'package:nexapos_mobile/features/checkout/cart_state.dart';
import 'package:nexapos_mobile/features/checkout/held_sales_notifier.dart';
import 'package:nexapos_mobile/features/products/products_screen.dart';

/// Chemist features (1.0.100) in the cart: a medicine sold in packs asks how it is sold (single unit or a pack, each at
/// its own price, each its own line); a prescription-only medicine asks for the prescription before the sale - and with
/// the switch off, neither is asked.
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

/// Says which cart needs a prescription (as the real service does with the switch on) and records the sales asked for,
/// refusing them so the screen stays where it is.
class _RecordingCheckout implements CheckoutService {
  final sales = <({List<CartItem> cart, Prescription? prescription})>[];
  var asked = 0;

  @override
  Future<String?> prescriptionOnlyIn(List<CartItem> cart) async {
    asked++;
    return cart.any((i) => i.productId == 'amoxil') ? 'Amoxil' : null;
  }

  @override
  Future<Result<Sale>> checkout({
    required List<CartItem> cart,
    required Money discount,
    String customerName = '',
    String customerPhone = '',
    required String saleType,
    required String paymentMethod,
    String? referenceNote,
    required String userId,
    Money? cashReceived,
    String? saleId,
    String? saleNumber,
    Prescription? prescription,
  }) async {
    sales.add((cart: cart, prescription: prescription));
    return const Result.failure('Pretend the sale was refused.');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const strip = ProductPack(name: 'Strip', units: 10, retailPrice: Money(4500));
const box = ProductPack(name: 'Box', units: 100, retailPrice: Money(40000));

const panadol = Product(
  id: 'panadol',
  sku: 'PAN',
  name: 'Panadol',
  categoryId: 'c1',
  retailPrice: Money(500),
  wholesalePrice: Money(500),
  costPrice: Money(300),
  stockQty: 250,
  reorderLevel: 2,
  status: 'active',
  packs: [strip, box],
);

const amoxil = Product(
  id: 'amoxil',
  sku: 'AMX',
  name: 'Amoxil',
  categoryId: 'c1',
  retailPrice: Money(1500),
  wholesalePrice: Money(1500),
  costPrice: Money(900),
  stockQty: 40,
  reorderLevel: 2,
  status: 'active',
  prescriptionOnly: true,
);

void main() {
  late ProviderContainer container;
  late _RecordingCheckout checkout;

  Future<void> pumpCart(WidgetTester tester, {required bool chemistOn}) async {
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.runAsync(() => BusinessSettingsRepositoryImpl(db, db.businessSettingsDao, SyncMetadataService(db),
            const _FixedClock())
        .updateChemistFeatures(enabled: chemistOn, expiryWarningDays: 90));
    checkout = _RecordingCheckout();
    container = ProviderContainer(overrides: [
      sessionProvider.overrideWith(_Session.new),
      appDatabaseProvider.overrideWithValue(db),
      allProductsProvider.overrideWith((ref) async => const [panadol, amoxil]),
      productRepositoryProvider.overrideWithValue(const _NoopProductRepository()),
      checkoutServiceProvider.overrideWithValue(checkout),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MaterialApp(home: CartScreen())));
    await tester.pumpAndSettle();
  }

  Future<void> pick(WidgetTester tester, String query, String productId) async {
    await tester.enterText(find.byKey(const Key('cart-search')), query);
    await tester.pump();
    await tester.tap(find.byKey(Key('cart-search-result-$productId')));
    await tester.pumpAndSettle();
  }

  List<CartItem> lines() => container.read(cartProvider).items;

  testWidgets('2.1.5: "10% off" gives a tenth of the subtotal, follows the cart, and a typed amount ends it',
      (tester) async {
    await pumpCart(tester, chemistOn: true);
    await pick(tester, 'pana', 'panadol');
    await tester.tap(find.byKey(const Key('pack-choice-Strip')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('cart-discount-10')));
    await tester.tap(find.byKey(const Key('cart-discount-10')));
    await tester.pumpAndSettle();
    var cart = container.read(cartProvider);
    expect(cart.discountPercent, 10);
    expect(cart.appliedDiscount, const Money(450), reason: '10% of 45.00');
    expect(find.text('Discount (10%)'), findsOneWidget);
    String typed() => tester
        .widget<EditableText>(
            find.descendant(of: find.byKey(const Key('cart-discount')), matching: find.byType(EditableText)))
        .controller
        .text;
    expect(typed(), '4.50');

    // another strip: the discount follows
    await pick(tester, 'pana', 'panadol');
    await tester.tap(find.byKey(const Key('pack-choice-Strip')));
    await tester.pumpAndSettle();
    cart = container.read(cartProvider);
    expect(cart.appliedDiscount, const Money(900));
    expect(typed(), '9.00');
    final held = HeldSale(id: 'h', label: 'Jane', heldAt: DateTime(2026), heldBy: 'Owner', cart: cart);
    expect(held.total, const Money(8100), reason: 'a held sale keeps it');

    await tester.ensureVisible(find.byKey(const Key('cart-discount')));
    await tester.enterText(find.byKey(const Key('cart-discount')), '5');
    await tester.pump();
    cart = container.read(cartProvider);
    expect(cart.discountPercent, 0, reason: 'typing an amount is the manual discount');
    expect(cart.appliedDiscount, const Money(500));
    expect(tester.widget<FilterChip>(find.byKey(const Key('cart-discount-10'))).selected, isFalse);

    // on, then off again: no discount
    await tester.tap(find.byKey(const Key('cart-discount-10')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cart-discount-10')));
    await tester.pumpAndSettle();
    expect(container.read(cartProvider).appliedDiscount, const Money.zero());
  });

  testWidgets('2.1.5: without Chemist features there is no 10% button', (tester) async {
    await pumpCart(tester, chemistOn: false);
    expect(find.byKey(const Key('cart-discount')), findsOneWidget);
    expect(find.byKey(const Key('cart-discount-10')), findsNothing);
  });

  test('2.1.5: a cart kept with a percent discount comes back with it; an older draft has none', () {
    const cart = CartState(discountPercent: 10);
    expect(cartStateFromJson(cartStateToJson(cart)).discountPercent, 10);
    final older = cartStateToJson(const CartState())..remove('discountPercent');
    expect(cartStateFromJson(older).discountPercent, 0);
  });

  testWidgets('a medicine sold in packs asks how it is sold; each pack is its own line at its own price', (tester) async {
    await pumpCart(tester, chemistOn: true);
    await pick(tester, 'pana', 'panadol');
    expect(find.text('Sell Panadol by'), findsOneWidget);
    expect(find.text('Single unit'), findsOneWidget);
    expect(find.text('Strip (10)'), findsOneWidget);
    expect(find.text('Box (100)'), findsOneWidget);
    expect(find.text('25 in stock'), findsOneWidget, reason: '250 tablets make 25 strips');

    await tester.tap(find.byKey(const Key('pack-choice-Strip')));
    await tester.pumpAndSettle();
    expect(lines(), hasLength(1));
    expect(lines().single.packName, 'Strip');
    expect(lines().single.packUnits, 10);
    expect(lines().single.unitPrice, const Money(4500));
    expect(lines().single.costPrice, const Money(3000));
    expect(find.text('Panadol Strip (10)'), findsOneWidget);

    // picked again: asked again (it is in the cart, but maybe as another pack)
    await pick(tester, 'pana', 'panadol');
    await tester.tap(find.byKey(const Key('pack-choice-single')));
    await tester.pumpAndSettle();
    await pick(tester, 'pana', 'panadol');
    await tester.tap(find.byKey(const Key('pack-choice-Strip')));
    await tester.pumpAndSettle();
    expect(lines(), hasLength(2));
    expect(lines().firstWhere((l) => l.packName == 'Strip').quantity, 2);
    expect(lines().firstWhere((l) => l.packName == null).unitPrice, const Money(500));
    expect(find.byKey(const Key('cart-line-plus-panadol')), findsOneWidget);
    expect(find.byKey(const Key('cart-line-plus-panadol-Strip')), findsOneWidget);

    // closing the question adds nothing
    await pick(tester, 'pana', 'panadol');
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(lines().fold(0, (sum, l) => sum + l.units), 21);

    // the search counts what is in the cart in single units
    await tester.enterText(find.byKey(const Key('cart-search')), 'pana');
    await tester.pump();
    expect(find.text('In cart × 21'), findsOneWidget);
  });

  testWidgets('a prescription-only medicine asks for the prescription before the sale, and the sale carries it',
      (tester) async {
    await pumpCart(tester, chemistOn: true);
    await pick(tester, 'amox', 'amoxil');
    expect(find.text('Sell Amoxil by'), findsNothing, reason: 'no packs: added at once');

    await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
    await tester.pumpAndSettle();
    expect(find.text('Prescription'), findsOneWidget);
    expect(checkout.sales, isEmpty);

    // all three are needed
    await tester.enterText(find.byKey(const Key('rx-patient')), 'Mama Njeri');
    await tester.tap(find.byKey(const Key('rx-continue')));
    await tester.pumpAndSettle();
    expect(find.text("Enter the patient's name, the prescriber and the prescription number."), findsOneWidget);
    expect(checkout.sales, isEmpty);

    await tester.enterText(find.byKey(const Key('rx-prescriber')), ' Dr Otieno ');
    await tester.enterText(find.byKey(const Key('rx-number')), 'RX-0042');
    await tester.tap(find.byKey(const Key('rx-continue')));
    await tester.pumpAndSettle();
    expect(checkout.sales, hasLength(1));
    expect(checkout.sales.single.prescription,
        const Prescription(patientName: 'Mama Njeri', prescriberName: 'Dr Otieno', prescriptionNumber: 'RX-0042'));

    // tried again with the same cart: the fields come filled in
    await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const Key('rx-number'))).controller!.text, 'RX-0042');

    // cancelled: nothing is sold
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Cancel')));
    await tester.pumpAndSettle();
    expect(checkout.sales, hasLength(1));

    // another cart: nothing is filled in from the last customer
    container.read(cartProvider.notifier).addProduct(panadol);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const Key('rx-number'))).controller!.text, '');
  });

  testWidgets('a cart without a prescription-only medicine is sold without the question', (tester) async {
    await pumpCart(tester, chemistOn: true);
    container.read(cartProvider.notifier).addProduct(panadol);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
    await tester.pumpAndSettle();
    expect(find.text('Prescription'), findsNothing);
    expect(checkout.sales, hasLength(1));
    expect(checkout.sales.single.prescription, isNull);
  });

  testWidgets('with Chemist features off, nothing is asked: single units only, no prescription', (tester) async {
    await pumpCart(tester, chemistOn: false);
    await pick(tester, 'pana', 'panadol');
    expect(find.text('Sell Panadol by'), findsNothing);
    expect(lines().single.packName, isNull);
    await pick(tester, 'amox', 'amoxil');
    await tester.tap(find.widgetWithText(FilledButton, 'Complete Sale'));
    await tester.pumpAndSettle();
    expect(find.text('Prescription'), findsNothing);
    expect(checkout.asked, 0, reason: 'the service is not even asked');
    expect(checkout.sales.single.prescription, isNull);
  });
}

class _FixedClock implements Clock {
  const _FixedClock();
  @override
  DateTime now() => DateTime.utc(2026, 12, 5, 9);
}
