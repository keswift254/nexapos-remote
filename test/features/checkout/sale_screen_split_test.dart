import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:nexapos_mobile/app.dart';
import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/core/result.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/local/database.dart'
    hide Product, Sale, User;
import 'package:nexapos_mobile/data/repositories/product_repository_impl.dart';
import 'package:nexapos_mobile/data/update/update_gateway.dart';
import 'package:nexapos_mobile/domain/entities/cart_item.dart';
import 'package:nexapos_mobile/domain/entities/paystack_credentials.dart';
import 'package:nexapos_mobile/domain/entities/prescription.dart';
import 'package:nexapos_mobile/domain/entities/product.dart';
import 'package:nexapos_mobile/domain/entities/sale.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/repositories/product_repository.dart';
import 'package:nexapos_mobile/domain/services/checkout_service.dart';
import 'package:nexapos_mobile/domain/services/license_service.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/domain/services/update_service.dart';
import 'package:nexapos_mobile/features/checkout/cart_notifier.dart';
import 'package:nexapos_mobile/features/checkout/cart_screen.dart';
import 'package:nexapos_mobile/features/products/products_screen.dart';
import 'package:nexapos_mobile/features/settings/payment_settings_screen.dart'
    show currentPaymentCredentialsProvider;

import '../../support/fake_secure_storage.dart';

/// The owner, 2026-12-05: "I just click on new sale I'm taken directly to cart and in the cart the screen splits into
/// two" - the search with the shop's items under it on one side, the added items, totals and discounts on the other.
/// And "M-Pesa Prompt" is now "M-Pesa", in Safaricom's green; "M-Pesa Till/Paybill" is now "Pochi/Buy Goods/Paybill".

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
  Never noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} was not expected');
}

/// Remembers the sales the screen asked for and refuses them, so the screen stays where it is.
class _RecordingCheckout implements CheckoutService {
  final sales = <String>[];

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
    sales.add(paymentMethod);
    return const Result.failure('Pretend the sale was refused.');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoUpdates implements UpdateService {
  @override
  Future<UpdateCheckResult> checkForUpdate() async =>
      const UpdateCheckResult(currentVersion: '2.1.2', updateAvailable: false);

  @override
  Future<Result<void>> install(
    LatestVersionInfo info, {
    void Function(double)? onProgress,
  }) async => const Result.failure('not in this test');
}

const _soda = Product(
  id: 'p1',
  sku: 'SKU-1',
  name: 'Soda 500ml',
  categoryId: 'c1',
  retailPrice: Money(15000),
  wholesalePrice: Money(12000),
  costPrice: Money(8000),
  stockQty: 20,
  reorderLevel: 2,
  status: 'active',
);

const _bread = Product(
  id: 'p2',
  sku: 'SKU-2',
  name: 'Brown Bread',
  categoryId: 'c1',
  retailPrice: Money(6000),
  wholesalePrice: Money(5000),
  costPrice: Money(4000),
  stockQty: 10,
  reorderLevel: 2,
  status: 'active',
);

void main() {
  late ProviderContainer container;
  late _RecordingCheckout checkout;

  Future<void> pumpSale(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    checkout = _RecordingCheckout();
    container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWith(_Session.new),
        appDatabaseProvider.overrideWithValue(db),
        allProductsProvider.overrideWith((ref) async => [_soda, _bread]),
        productRepositoryProvider.overrideWithValue(
          const _NoopProductRepository(),
        ),
        checkoutServiceProvider.overrideWithValue(checkout),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: CartScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder items() => find.byKey(const Key('sale-items-pane'));
  Finder cartPane() => find.byKey(const Key('sale-cart-pane'));
  Finder complete() => find.widgetWithText(FilledButton, 'Complete Sale');

  testWidgets(
    'a PC screen: the search and the items on the left, the cart with its totals and buttons on the right',
    (tester) async {
      await pumpSale(tester, const Size(1366, 768));
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text('New Sale'),
        ),
        findsOneWidget,
      );

      final left = tester.getRect(items());
      final right = tester.getRect(cartPane());
      expect(
        left.right,
        lessThanOrEqualTo(right.left),
        reason: 'side by side, the items first',
      );
      expect(left.top, right.top);
      expect(
        left.width,
        closeTo(right.width, 2),
        reason: 'the screen split in two',
      );

      // the search at the top of the items side, and every item under it with nothing typed
      expect(
        find.descendant(
          of: items(),
          matching: find.byKey(const Key('cart-search')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: items(), matching: find.text('Soda 500ml')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: items(), matching: find.text('Brown Bread')),
        findsOneWidget,
      );

      // the cart side: totals, discount and the buttons
      for (final part in [
        find.text('Subtotal'),
        find.widgetWithText(TextField, 'Discount'),
        complete(),
        find.widgetWithText(OutlinedButton, 'Hold'),
      ]) {
        expect(find.descendant(of: cartPane(), matching: part), findsOneWidget);
      }
      expect(find.text('Your cart is empty.'), findsOneWidget);

      // one tap on an item puts it in the cart, on the other side
      await tester.tap(
        find.descendant(of: items(), matching: find.text('Soda 500ml')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(container.read(cartProvider).items.single.name, 'Soda 500ml');
      expect(
        find.descendant(of: cartPane(), matching: find.text('Soda 500ml')),
        findsOneWidget,
      );
      expect(find.text('Cart · 1 item'), findsOneWidget);

      // Adding an item shows it in the cart immediately without a pop-up.
      expect(find.text('Added "Soda 500ml".'), findsNothing);
      await tester.tap(complete());
      await tester.pumpAndSettle();
      expect(checkout.sales, ['cash']);
    },
  );

  testWidgets(
    'a phone: the items on top, the cart under them, the buttons at the foot of the screen',
    (tester) async {
      await pumpSale(tester, const Size(400, 800));
      final top = tester.getRect(items());
      final under = tester.getRect(cartPane());
      expect(top.bottom, lessThanOrEqualTo(under.top));
      expect(top.width, 400);
      expect(under.width, 400);
      expect(
        find.descendant(of: items(), matching: find.text('Brown Bread')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: cartPane(), matching: complete()),
        findsNothing,
        reason: "the screen's own bottom bar",
      );
      expect(
        tester.getRect(complete()).top,
        greaterThanOrEqualTo(under.bottom),
      );

      await tester.tap(
        find.descendant(of: items(), matching: find.text('Brown Bread')),
      );
      await tester.pumpAndSettle();
      expect(container.read(cartProvider).items.single.name, 'Brown Bread');
      expect(
        find.descendant(of: cartPane(), matching: find.text('Brown Bread')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'the payment choices are Cash, M-Pesa (in Safaricom green) and Pochi/Buy Goods/Paybill',
    (tester) async {
      await pumpSale(tester, const Size(1366, 900));
      container.read(cartProvider.notifier).addProduct(_soda);
      await tester.pumpAndSettle();

      expect(find.widgetWithText(ChoiceChip, 'Cash'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'M-Pesa'), findsOneWidget);
      expect(
        find.widgetWithText(ChoiceChip, 'Pochi/Buy Goods/Paybill'),
        findsOneWidget,
      );
      expect(find.text('M-Pesa Prompt'), findsNothing);
      expect(find.text('M-Pesa Till/Paybill'), findsNothing);

      ChoiceChip mpesa() =>
          tester.widget<ChoiceChip>(find.byKey(const Key('payment-mpesa')));
      Color? labelColor() =>
          DefaultTextStyle.of(tester.element(find.text('M-Pesa'))).style.color;

      // not chosen: a green outline and green writing
      expect(mpesa().selected, isFalse);
      expect(mpesa().side?.color, safaricomGreen);
      expect(labelColor(), safaricomGreenDeep);

      await tester.tap(find.byKey(const Key('payment-mpesa')));
      await tester.pumpAndSettle();

      // chosen: filled green with white writing, and the button that sends the prompt is green too
      expect(container.read(cartProvider).paymentMethod, 'paystack');
      expect(mpesa().selected, isTrue);
      expect(mpesa().selectedColor, safaricomGreenDeep);
      expect(labelColor(), Colors.white);
      final send = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Send M-Pesa prompt'),
      );
      expect(send.style?.backgroundColor?.resolve({}), safaricomGreenDeep);
      expect(send.style?.foregroundColor?.resolve({}), Colors.white);

      // the other methods keep the usual look, and Complete Sale is not green
      await tester.tap(find.widgetWithText(ChoiceChip, 'Cash'));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(complete()).style, isNull);
    },
  );

  testWidgets(
    'the shop greens stay easy to read: white on the darker green, the darker green on white',
    (tester) async {
      double contrast(Color a, Color b) {
        final la = a.computeLuminance(), lb = b.computeLuminance();
        final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
        return (hi + 0.05) / (lo + 0.05);
      }

      expect(
        contrast(Colors.white, safaricomGreenDeep),
        greaterThanOrEqualTo(4.5),
      );
      // and Safaricom's own green on the dark theme's background
      expect(
        contrast(safaricomGreen, const Color(0xFF121318)),
        greaterThanOrEqualTo(4.5),
      );
    },
  );

  group('opening the sale screen', () {
    Future<(ProviderContainer, GoRouter, AppDatabase)> start(
      WidgetTester tester,
    ) async {
      installFakeSecureStorage();
      tester.view.physicalSize = const Size(1366, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWith((ref) => db),
          hasCachedLicenseProvider.overrideWith((ref) async => true),
          hasAnyUsersProvider.overrideWith((ref) async => true),
          currentPaymentCredentialsProvider.overrideWith(
            (ref) async => const PaystackCredentials(
              baseUrl: 'https://test.example',
              apiKey: 'test',
              currency: 'KES',
              defaultEmail: '',
            ),
          ),
          sessionProvider.overrideWith(_Session.new),
          updateServiceProvider.overrideWith((ref) => _NoUpdates()),
        ],
      );
      final router = container.read(routerProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();
      return (container, router, db);
    }

    Future<void> finish(
      WidgetTester tester,
      ProviderContainer container,
      AppDatabase db,
    ) async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await db.close();
    }

    String path(GoRouter router) =>
        router.routeInformationProvider.value.uri.path;
    Finder saleScreens() => find.byType(CartScreen, skipOffstage: false);

    testWidgets(
      'New Sale on the dashboard goes straight to the sale screen (no separate list of items first)',
      (tester) async {
        final (container, router, db) = await start(tester);
        expect(path(router), '/');
        await tester.tap(find.byKey(const Key('dashboard-new-sale')));
        await tester.pumpAndSettle();
        expect(saleScreens(), findsOneWidget);
        expect(find.byKey(const Key('sale-items-pane')), findsOneWidget);
        expect(find.byKey(const Key('sale-cart-pane')), findsOneWidget);

        // the old New Sale address opens the same screen
        router.go('/');
        await tester.pumpAndSettle();
        expect(saleScreens(), findsNothing);
        router.push('/new-sale');
        await tester.pumpAndSettle();
        expect(saleScreens(), findsOneWidget);
        await finish(tester, container, db);
      },
    );

    testWidgets(
      'F2 / F4 open it from anywhere, and never a second one over it: the cursor goes to its search',
      (tester) async {
        final (container, router, db) = await start(tester);
        openSaleScreen(router);
        await tester.pumpAndSettle();
        expect(saleScreens(), findsOneWidget);

        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        openSaleScreen(router);
        await tester.pumpAndSettle();
        openSaleScreen(router);
        await tester.pumpAndSettle();
        expect(
          saleScreens(),
          findsOneWidget,
          reason: 'still the one sale screen',
        );
        final search = tester.widget<TextField>(
          find.byKey(const Key('cart-search')),
        );
        expect(search.focusNode!.hasFocus, isTrue);

        // gone (back on the dashboard): F2 opens it again
        router.go('/');
        await tester.pumpAndSettle();
        expect(saleScreens(), findsNothing);
        openSaleScreen(router);
        await tester.pumpAndSettle();
        expect(saleScreens(), findsOneWidget);
        await finish(tester, container, db);
      },
    );
  });
}
